import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/catalogue.dart' show StreamQuality;
import 'package:mai_an_core/shared_settings.dart';

import '../core/app_config.dart';
import '../data/library_repository.dart';
import '../settings/config_controller.dart';

/// The phone's half of the shared settings (5.3): accent colour, library
/// sort, default quality and default format are the same on every device.
///
/// They stay in config.toml, as before; the default format, which is chosen
/// on a computer, in prefs, where what streams and what is kept is. A choice made here goes out to the
/// household, one made elsewhere replaces the one here
/// ([sharedSettingStep]); what was last agreed is kept in prefs.
class SharedSettingsBridge {
  SharedSettingsBridge({
    required this.repository,
    required this.settings,
    required Object? Function(String) pref,
    required Future<void> Function(String, Object?) savePref,
    this.onSort,
    this.onSmaller,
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

  static const markPref = 'shared_setting_marks';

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
    }.trim();
    return switch (s) {
          SharedSetting.accent => s.parse(
            AppConfig.legacyAccents[raw.toUpperCase()] ?? raw,
          ),
          _ => s.parse(raw.toLowerCase()),
        } ??
        s.initial;
  }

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

  bool _running = false;
  bool _again = false;

  /// One pass over the settings. Runs at start, after each sync round and
  /// when the settings change; one at a time.
  Future<void> reconcile() async {
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    try {
      do {
        _again = false;
        await _reconcileOnce();
      } while (_again);
    } catch (e) {
      debugPrint('shared settings: $e');
    } finally {
      _running = false;
    }
  }

  Future<void> _reconcileOnce() async {
    final repo = repository();
    if (repo == null || !repo.writable) return;
    final cells = await repo.sharedSettings();
    final marks = _marks();
    var changed = false;
    for (final s in SharedSetting.values) {
      final here = localValue(s);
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
        case SharedStep.apply:
          if (!await _apply(s, cell!.value!)) continue;
          mark = (value: cell.value!, clock: cell.clock);
      }
      if (mark == last) continue;
      marks[s.key] = mark;
      changed = true;
    }
    if (changed) {
      await _savePref(markPref, {
        for (final e in marks.entries)
          e.key: {'value': e.value.value, 'clock': e.value.clock},
      });
    }
  }
}
