/// What both iPhone Soulseek search screens show about the search text:
/// what was actually searched, "Search as typed", "Did you mean?" choices
/// and short evidence-based hints. Every action here is an explicit tap that
/// runs one search; showing it sends nothing.
library;

import 'dart:isolate';

import 'package:flutter/material.dart';

import '../data/library_repository.dart';
import '../ui/tokens.dart';
import 'soulseek_query.dart';

/// Libraries up to this many tracks build their vocabulary inline.
const kSpellingInlineTracks = 2000;

/// Builds the spelling vocabulary from the library at most every two
/// minutes, and again when a remembered choice changes it. Local only.
class SpellingVocabularyCache {
  SpellingVocabularyCache({
    DateTime Function()? now,
    SoulseekQueryMemory? memory,
  }) : _now = now ?? DateTime.now,
       memory = memory ?? SoulseekQueryMemory.shared;

  final DateTime Function() _now;
  final SoulseekQueryMemory memory;
  static const _fresh = Duration(minutes: 2);

  SpellingVocabulary? _built;
  DateTime? _at;
  int _revision = -1;
  Future<SpellingVocabulary>? _pending;

  /// Static so the isolate's closure carries only the names.
  static Future<SpellingVocabulary> _offThread(
    Set<(String, SpellingEvidence)> names,
    List<String> chosen,
  ) => Isolate.run(() => SpellingVocabulary.build(names, chosen: chosen));

  Future<SpellingVocabulary> of(Future<List<Track>?> Function() tracks) {
    final built = _built;
    final at = _at;
    if (built != null &&
        at != null &&
        _revision == memory.revision &&
        _now().difference(at) < _fresh) {
      return Future.value(built);
    }
    return _pending ??= () async {
      try {
        final revision = memory.revision;
        final list = await tracks() ?? const <Track>[];
        final names = <(String, SpellingEvidence)>{
          for (final t in list) ...{
            (t.artist, SpellingEvidence.artist),
            (t.album, SpellingEvidence.album),
            (t.title, SpellingEvidence.track),
          },
        };
        final chosen = memory.chosen.toList();
        // A large library is folded off the UI isolate so submitting never
        // stutters; small ones are quicker inline.
        final v = list.length > kSpellingInlineTracks
            ? await _offThread(names, chosen)
            : SpellingVocabulary.build(names, chosen: chosen);
        _built = v;
        _at = _now();
        _revision = revision;
        return v;
      } catch (_) {
        return SpellingVocabulary.build(const [], memory: memory);
      } finally {
        _pending = null;
      }
    }();
  }
}

/// The search text card under a submitted Soulseek search. Null pieces are
/// left out; nothing is drawn when every piece is empty.
class SoulseekQueryNotes extends StatelessWidget {
  const SoulseekQueryNotes({
    super.key,
    this.searched,
    this.typed,
    this.onSearchAsTyped,
    this.choices = const [],
    this.onChoose,
    this.hints = const [],
    this.hintAction,
    this.onHintAction,
  });

  /// What went to Soulseek when it differs from [typed].
  final String? searched;
  final String? typed;
  final VoidCallback? onSearchAsTyped;
  final List<SpellingChoice> choices;
  final ValueChanged<SpellingChoice>? onChoose;

  /// Short lines that explain the outcome from what is known.
  final List<String> hints;
  final String? hintAction;
  final VoidCallback? onHintAction;

  static bool shows({
    String? searched,
    List<SpellingChoice> choices = const [],
    List<String> hints = const [],
  }) => searched != null || choices.isNotEmpty || hints.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    if (!shows(searched: searched, choices: choices, hints: hints)) {
      return const SizedBox.shrink();
    }
    final tones = context.tones;
    final accent = Theme.of(context).colorScheme.primary;
    final body = TextStyle(color: tones.text, fontSize: 13, height: 1.3);
    final dim = TextStyle(color: tones.dim, fontSize: 12, height: 1.3);
    final children = <Widget>[];

    if (searched case final s?) {
      children.add(
        Semantics(
          liveRegion: true,
          child: Text.rich(
            TextSpan(
              text: 'Searched for ',
              children: [
                TextSpan(
                  text: '“$s”',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ],
            ),
            style: body,
          ),
        ),
      );
      if (typed != null && onSearchAsTyped != null) {
        children.add(
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Semantics(
              button: true,
              label: 'Search as typed: $typed',
              excludeSemantics: true,
              onTap: onSearchAsTyped,
              child: TextButton.icon(
                key: const ValueKey('soulseek-search-as-typed'),
                onPressed: onSearchAsTyped,
                icon: const Icon(Icons.undo_rounded, size: 18),
                label: const Text('Search as typed'),
              ),
            ),
          ),
        );
      }
    }

    if (choices.isNotEmpty && onChoose != null) {
      final large = MediaQuery.textScalerOf(context).scale(15) > 20;
      if (children.isNotEmpty) children.add(const SizedBox(height: 4));
      children.add(
        Semantics(header: true, child: Text('Did you mean', style: body)),
      );
      for (final c in choices) {
        children.add(
          Semantics(
            button: true,
            label: 'Search for ${c.query}. ${c.evidence.label}',
            excludeSemantics: true,
            onTap: () => onChoose!(c),
            child: TextButton(
              key: ValueKey('soulseek-did-you-mean-${c.query}'),
              onPressed: () => onChoose!(c),
              style: TextButton.styleFrom(
                alignment: AlignmentDirectional.centerStart,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                minimumSize: const Size(
                  kMinInteractiveDimension,
                  kMinInteractiveDimension,
                ),
              ),
              child: Row(
                children: [
                  if (!large) ...[
                    Icon(Icons.spellcheck_rounded, size: 18, color: accent),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          c.query,
                          style: TextStyle(
                            color: accent,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (!large) Text(c.evidence.label, style: dim),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        // Keep even a long choice tappable in a short viewport. Its
        // provenance is already part of the spoken action.
        if (large) {
          children.add(
            ExcludeSemantics(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                child: Text(c.evidence.label, style: dim),
              ),
            ),
          );
        }
      }
    }

    if (hints.isNotEmpty) {
      if (children.isNotEmpty) children.add(const SizedBox(height: 4));
      for (final h in hints) {
        children.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Text(h, style: dim.copyWith(fontSize: 13)),
          ),
        );
      }
      if (hintAction != null && onHintAction != null) {
        children.add(
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              onPressed: onHintAction,
              child: Text(hintAction!),
            ),
          ),
        );
      }
    }

    return Container(
      key: const ValueKey('soulseek-query-notes'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 8, 6, 4),
      decoration: BoxDecoration(
        border: Border.all(color: tones.tintEdge(tones.dim)),
        borderRadius: BorderRadius.circular(Tokens.radiusCard),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}
