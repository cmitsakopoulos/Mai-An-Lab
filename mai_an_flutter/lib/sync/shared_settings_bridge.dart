import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/catalogue.dart' show StreamQuality;
import 'package:mai_an_core/shared_settings.dart';

import '../assistant/llm_engine.dart' show defaultGeminiModel;
import '../core/app_config.dart';
import '../data/library_repository.dart';
import '../settings/config_controller.dart';
import '../ui/tokens.dart' show CategoryStyle;

/// The phone's half of the shared settings (5.3): the same on every device,
/// until one keeps its own.
///
/// They stay in config.toml, as before; the default format, which is chosen
/// on a computer, in prefs, where what streams and what is kept is. A choice
/// made here goes out to the household, one made elsewhere replaces the one
/// here ([sharedSettingStep]); what was last agreed is kept in prefs. One
/// this phone keeps for itself ([DeviceChoices]) does neither.
///
/// A change made in Settings waits until it is said whom it is for
/// ([changing], [save]); [settle] sends it where the setting was before.
class SharedSettingsBridge extends ChangeNotifier {
  SharedSettingsBridge({
    required this.repository,
    required this.settings,
    required Object? Function(String) pref,
    required Future<void> Function(String, Object?) savePref,
    this.onSort,
    this.onSmaller,
    this.streams,
    this.passOn,
  }) : _pref = pref,
       _savePref = savePref;

  final LibraryRepository? Function() repository;
  final ConfigController settings;
  final Object? Function(String) _pref;
  final Future<void> Function(String, Object?) _savePref;

  /// The library's sort was changed on another device: the open list follows.
  final void Function(String sort)? onSort;

  /// The default format was changed on another device.
  final void Function()? onSmaller;

  /// What this phone streams in, for the others to see; null where it
  /// doesn't.
  final ({String? wifi, String? metered}) Function()? streams;

  /// Something was chosen for the others: sent now, when one is connected.
  final void Function()? passOn;

  static const markPref = 'shared_setting_marks';

  /// Who uses what, as last read.
  SettingsAcross get across => _across;
  SettingsAcross _across = const SettingsAcross();

  /// Changed in Settings, and not yet said for whom.
  Set<SharedSetting> get pending => _pending;
  final _pending = <SharedSetting>{};

  /// What each was before the change.
  final _before = <SharedSetting, String>{};

  /// [s] is about to change here. Asked about only where another device has
  /// it too.
  void changing(SharedSetting s) {
    final others = _across.devices.any(
      (d) => d.uid != _across.me && _across.valueOf(d, s.key) != null,
    );
    if (!others || _pending.contains(s)) return;
    _before[s] = localValue(s);
    _pending.add(s);
    notifyListeners();
  }

  /// Saves what is [pending] on this phone alone, or for everyone.
  Future<void> save({required bool household}) => _locked(() async {
    final repo = repository(), todo = [..._pending];
    _forget(todo);
    if (repo == null || !repo.writable) return;
    for (final s in todo) {
      final here = localValue(s);
      if (!household) {
        await repo.keepOwnSetting(s.key, here);
        continue;
      }
      await repo.keepOwnSetting(s.key, null);
      final clock = await repo.shareSetting(s.key, here);
      await _mark(s, (value: here, clock: clock));
    }
    await _reconcileOnce();
    if (household) passOn?.call();
  });

  /// Left without a word: each goes where it was kept before.
  Future<void> settle() async {
    if (_pending.isEmpty) return;
    _forget([..._pending]);
    await reconcile();
  }

  void _forget(Iterable<SharedSetting> done) {
    _pending.removeAll(done);
    done.forEach(_before.remove);
    notifyListeners();
  }

  /// Lets go of this phone's own [s] for the household's.
  Future<void> follow(SharedSetting s) => _locked(() async {
    final repo = repository();
    if (repo == null || !repo.writable) return;
    _forget([s]);
    // Without a mark the household's value wins over the one here.
    await _mark(s, null);
    await repo.keepOwnSetting(s.key, null);
    final cell = (await repo.sharedSettings())[s.key];
    if (cell == null) await _apply(s, s.initial);
    await _reconcileOnce();
    passOn?.call();
  });

  /// The icon of the device [uid], on every device; null for its usual one.
  Future<void> pickIcon(String uid, String? icon) => _locked(() async {
    final repo = repository();
    if (repo == null || !repo.writable) return;
    await repo.pickDeviceIcon(uid, icon);
    await _look(repo);
    passOn?.call();
  });

  /// This phone's own value, as the household writes it.
  String localValue(SharedSetting s) {
    final raw = switch (s) {
      SharedSetting.accent => settings.string(
        'appearance',
        'accent_color',
        s.initial,
      ),
      SharedSetting.librarySort => settings.string(
        'general',
        'library_sort',
        s.initial,
      ),
      SharedSetting.defaultQuality => settings.string(
        'general',
        'default_quality',
        s.initial,
      ),
      SharedSetting.smallerFormat =>
        '${_pref(StreamQuality.smallerPref) ?? s.initial}',
      SharedSetting.colorStyle =>
        settings.config.libraryTabs.categoryStyle == CategoryStyle.multi
            ? 'multi'
            : 'harmonised',
      SharedSetting.libraryViews => _on(s, (v) => ('appearance', 'show_$v')),
      SharedSetting.searchLanding => _on(s, (v) => ('landing', _landing(v))),
      SharedSetting.jarvis =>
        settings.config.assistant.llmEnabled ? 'on' : 'off',
      SharedSetting.jarvisModel =>
        switch (settings.config.assistant.geminiModel) {
          defaultGeminiModel => '',
          final m => m,
        },
      SharedSetting.jarvisInstructions =>
        settings.config.assistant.personalityPrompt,
    }.trim();
    return switch (s) {
          SharedSetting.accent => s.parse(
            AppConfig.legacyAccents[raw.toUpperCase()] ?? raw,
          ),
          SharedSetting.jarvisModel ||
          SharedSetting.jarvisInstructions => s.parse(raw),
          _ => s.parse(raw.toLowerCase()),
        } ??
        s.initial;
  }

  /// A landing section's key in config.toml: an older word for one of them.
  static String _landing(String v) =>
      v == 'new_releases' || v.startsWith('show_')
      ? v
      : 'show_${v == 'most_listened' ? 'search_history' : v}';

  /// Which of [s]'s choices are switched on, as the pages read them.
  String _on(SharedSetting s, (String, String) Function(String) at) => [
    for (final v in s.choices!)
      if (switch (settings.value(at(v).$1, at(v).$2)) {
        null => s.initial.split(',').contains(v),
        final bool b => b,
        final x => const {'true', '1', 'yes'}.contains('$x'.toLowerCase()),
      })
        v,
  ].join(',');

  Future<bool> _apply(SharedSetting s, String value) async {
    if (s == SharedSetting.smallerFormat) {
      await _savePref(StreamQuality.smallerPref, value);
      onSmaller?.call();
      return true;
    }
    final ok = await settings.update(switch (s) {
      SharedSetting.accent => {
        'appearance': {'accent_color': value},
      },
      SharedSetting.librarySort => {
        'general': {'library_sort': value, 'default_sort': value},
      },
      SharedSetting.defaultQuality => {
        'general': {'default_quality': value},
      },
      SharedSetting.smallerFormat => const {},
      SharedSetting.colorStyle => {
        'appearance': {'pill_style': CategoryStyle.fromConfig(value).config},
      },
      SharedSetting.libraryViews => {
        'appearance': {
          for (final v in s.choices!) 'show_$v': value.split(',').contains(v),
        },
      },
      SharedSetting.searchLanding => {
        'landing': {
          for (final v in s.choices!) _landing(v): value.split(',').contains(v),
        },
      },
      SharedSetting.jarvis => {
        'assistant': {'llm_enabled': value == 'on'},
      },
      SharedSetting.jarvisModel => {
        'assistant': {
          'gemini_model': value.isEmpty ? defaultGeminiModel : value,
        },
      },
      SharedSetting.jarvisInstructions => {
        'assistant': {'personality_prompt': value},
      },
    });
    if (ok && s == SharedSetting.librarySort) onSort?.call(value);
    return ok;
  }

  Map<String, SharedMark> _marks() {
    final v = _pref(markPref);
    return {
      if (v is Map)
        for (final e in v.entries)
          if (e.value case {'value': final String value})
            '${e.key}': (value: value, clock: (e.value as Map)['clock']),
    };
  }

  Future<void> _saveMarks(Map<String, SharedMark> marks) =>
      _savePref(markPref, {
        for (final e in marks.entries)
          e.key: {'value': e.value.value, 'clock': e.value.clock},
      });

  Future<void> _mark(SharedSetting s, SharedMark? mark) {
    final marks = _marks();
    if (mark == null) {
      marks.remove(s.key);
    } else {
      marks[s.key] = mark;
    }
    return _saveMarks(marks);
  }

  /// One thing at a time: they all read and write the same marks.
  Future<void> _locked(Future<void> Function() job) =>
      _tail = _tail.then((_) => job()).catchError((Object e) {
        debugPrint('shared settings: $e');
      });
  Future<void> _tail = Future.value();
  bool _again = false;

  /// One pass over the settings. Runs at start, after each sync round and
  /// when the settings change; one at a time.
  Future<void> reconcile() {
    if (_again) return _tail;
    _again = true;
    return _locked(() {
      _again = false;
      return _reconcileOnce();
    });
  }

  ({String? wifi, String? metered})? _told;

  /// What streams may have changed.
  void streamsChanged() {
    if (streams?.call() != _told) unawaited(reconcile());
  }

  Future<void> _look(LibraryRepository repo) async {
    final now = SettingsAcross.fromJson(await repo.settingsAcross());
    if (jsonEncode(now.toJson()) == jsonEncode(_across.toJson())) return;
    _across = now;
    notifyListeners();
  }

  Future<void> _reconcileOnce() async {
    final repo = repository();
    if (repo == null || !repo.writable) return;
    if (streams?.call() case final now? when now != _told) {
      await repo.tellSetting(DeviceChoices.wifi, now.wifi);
      await repo.tellSetting(DeviceChoices.metered, now.metered);
      _told = now;
    }
    await _look(repo);
    // Changed and changed back: nothing to ask.
    final back = [
      for (final s in _pending)
        if (localValue(s) == _before[s]) s,
    ];
    if (back.isNotEmpty) _forget(back);
    final cells = await repo.sharedSettings();
    final marks = _marks();
    var changed = false, own = false;
    for (final s in SharedSetting.values) {
      if (_pending.contains(s)) continue;
      final here = localValue(s);
      if (_across.isOwn(s.key)) {
        if (_across.here!.own[s.key] == here) continue;
        own = await repo.keepOwnSetting(s.key, here) || own;
        continue;
      }
      final cell = cells[s.key];
      final last = marks[s.key];
      final SharedMark mark;
      switch (sharedSettingStep(
        s,
        here: here,
        last: last,
        household: cell?.value,
        clock: cell?.clock,
      )) {
        case SharedStep.nothing:
          if (cell?.value == null) continue;
          mark = (value: here, clock: cell!.clock);
        case SharedStep.publish:
          mark = (value: here, clock: await repo.shareSetting(s.key, here));
          own = true;
        case SharedStep.apply:
          if (!await _apply(s, cell!.value!)) continue;
          mark = (value: cell.value!, clock: cell.clock);
      }
      if (mark == last) continue;
      marks[s.key] = mark;
      changed = true;
    }
    if (changed) await _saveMarks(marks);
    if (own) await _look(repo);
  }
}
