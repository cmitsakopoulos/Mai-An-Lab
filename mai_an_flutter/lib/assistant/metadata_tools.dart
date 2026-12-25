import 'dart:async';

import '../core/py_text.dart';
import '../core/py_values.dart';
import '../data/library_repository.dart';
import 'runner.dart';
import 'tool_executor.dart';

final _isoAlpha2 = {
  ...'''
AD AE AF AG AI AL AM AO AQ AR AS AT AU AW AX AZ BA BB BD BE BF BG BH BI BJ BL
BM BN BO BQ BR BS BT BV BW BY BZ CA CC CD CF CG CH CI CK CL CM CN CO CR CU CV
CW CX CY CZ DE DJ DK DM DO DZ EC EE EG EH ER ES ET FI FJ FK FM FO FR GA GB GD
GE GF GG GH GI GL GM GN GP GQ GR GS GT GU GW GY HK HM HN HR HT HU ID IE IL IM
IN IO IQ IR IS IT JE JM JO JP KE KG KH KI KM KN KP KR KW KY KZ LA LB LC LI LK
LR LS LT LU LV LY MA MC MD ME MF MG MH MK ML MM MN MO MP MQ MR MS MT MU MV MW
MX MY MZ NA NC NE NF NG NI NL NO NP NR NU NZ OM PA PE PF PG PH PK PL PM PN PR
PS PT PW PY QA RE RO RS RU RW SA SB SC SD SE SG SH SI SJ SK SL SM SN SO SR SS
ST SV SX SY SZ TC TD TF TG TH TJ TK TL TM TN TO TR TT TV TW TZ UA UG UM US UY
UZ VA VC VE VG VI VN VU WF WS YE YT ZA ZM ZW XK
'''
      .split(RegExp(r'\s+'))
      .where((s) => s.isNotEmpty),
};
const _countryAliases = {'UK': 'GB', 'EL': 'GR', 'EN': 'GB'};

/// `_clean_country`: a real ISO code, or ''.
String _cleanCountry(String raw) {
  final cc = _countryAliases[raw] ?? raw;
  return _isoAlpha2.contains(cc) ? cc : '';
}

/// `llm_tools.py`'s metadata write tool for [AssistantRunner]:
/// `apply_artist_metadata` (genres/country on one or many artists, gated on
/// a yes/no confirmation).
ToolHandler buildMetadataWriteHandler({
  required LibraryRepository? Function() repository,
  required Future<Object?> Function() refreshWalkModels,
}) {
  return (toolName, args, runner) async {
    final repo = repository();
    if (repo == null || !repo.writable) {
      return {'success': false, 'error': 'Library unavailable.'};
    }
    if (toolName == 'apply_artist_metadata') {
      return _apply(args, runner, repo, refreshWalkModels);
    }
    return {'success': false, 'error': 'Unknown tool: $toolName'};
  };
}

String _text(Object? v) => v is String ? v : (v == null ? '' : pyStr(v));

/// `_resolve_artist`: the exact (case-insensitive) library name first, else
/// the first fuzzy hit.
Future<String?> _resolveArtist(AssistantRunner runner, String name) async {
  final clean = pyStrip(name);
  if (clean.isEmpty) return null;
  final rows = await runner.library.getAllArtists(searchQuery: clean);
  final low = pyLower(clean);
  for (final r in rows) {
    if (pyLower(_text(r['name'])) == low) return r['name'] as String?;
  }
  return rows.isNotEmpty ? rows.first['name'] as String? : null;
}

/// Python's `repr()` of a short string.
String _repr(String s) => s.contains("'") && !s.contains('"')
    ? '"$s"'
    : "'${s.replaceAll("'", r"\'")}'";

/// `_apply_metadata`: REPLACES genres by default (mode "add" merges).
Future<Map<String, Object?>> _apply(
  Map<String, Object?> args,
  AssistantRunner runner,
  LibraryRepository repo,
  Future<Object?> Function() refresh,
) async {
  var requested = [
    for (final a in (args['artists'] as List?) ?? const [])
      if (pyStrip(_text(a)).isNotEmpty) _text(a),
  ];
  if (requested.isEmpty && pyTruthy(args['artist'])) {
    requested = [_text(args['artist'])];
  }
  final artists = <String>[], missing = <String>[];
  for (final n in requested.take(50)) {
    final a = await _resolveArtist(runner, n);
    if (a != null && !artists.contains(a)) {
      artists.add(a);
    } else if (a == null) {
      missing.add(n);
    }
  }
  if (artists.isEmpty) {
    final who = requested.map(_repr).join(', ');
    return {
      'success': false,
      'message': 'No library artist matching ${who.isEmpty ? 'that' : who}.',
    };
  }

  var genres = <String>[];
  for (final g in (args['genres'] as List?) ?? const []) {
    final t = pyLower(pyStrip(_text(g)));
    if (t.isNotEmpty && !genres.contains(t)) genres.add(t);
  }
  var country = pyStrip(_text(args['country'])).toUpperCase();
  if (country.isNotEmpty && _cleanCountry(country).isEmpty) {
    return {'success': false, 'error': "'$country' isn't an ISO country code."};
  }
  country = _cleanCountry(country);
  final replace =
      (pyTruthy(args['mode']) ? _text(args['mode']) : 'replace') != 'add';
  if (genres.isEmpty && country.isEmpty) {
    return {
      'success': false,
      'message': 'Give the genres and/or country to set.',
    };
  }

  var what = genres.join(', ');
  if (country.isNotEmpty) what = '$what${what.isNotEmpty ? ' · ' : ''}$country';
  final who = artists.length == 1 ? artists.first : '${artists.length} artists';
  final verb = replace && genres.isNotEmpty ? 'set' : 'tag';

  Future<AssistantResponse> doIt() async {
    if (replace && genres.isNotEmpty) {
      await repo.setArtistsGenres(
        artists,
        genres,
        country: country.isEmpty ? null : country,
      );
    } else {
      await repo.bulkTagArtists(
        artists,
        genre: genres.isEmpty ? null : genres.join(','),
        country: country.isEmpty ? null : country,
      );
    }
    unawaited(refresh());
    return AssistantResponse(
      spoken:
          'Done, sir. $who ${artists.length == 1 ? 'is' : 'are'} now $what.',
      displayed: 'Saved **$who** → $what. Auto-Play will use it from now on.',
    );
  }

  final listed = artists.take(8).join(', ') + (artists.length > 8 ? '…' : '');
  final note = missing.isNotEmpty
      ? " (couldn't find: ${missing.join(', ')})"
      : '';
  return runner.agentRequestConfirmation(
    spoken: 'Shall I $verb $who as $what, sir? Auto-Play will use it.',
    displayed:
        "${verb == 'set' ? 'Set' : 'Tag'} **$listed** as **$what**"
        "${verb == 'set' ? ' (replacing their genres)' : ''}?$note "
        'This changes what Auto-Play queues around them.',
    onYes: doIt,
  );
}
