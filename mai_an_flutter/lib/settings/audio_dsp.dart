import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:maian_native/maian_native.dart';

import '../analysis/library_analysis.dart';
import '../library/library_dialogs.dart' show confirmDelete;
import '../player/dsp.dart';
import '../player/punch.dart';
import '../player/sound_curves.dart';
import '../ui/anchored_menu.dart';
import '../ui/tokens.dart';
import 'punch_section.dart';
import 'settings_kit.dart';
import 'settings_page.dart';
import 'sound_graph.dart';

const kSystemPresets = [
  'Flat',
  'Rock',
  'Pop',
  'Jazz',
  'Classical',
  'Electronic',
  'Bass Booster',
  'Vocal Booster',
];

/// Settings → Audio & DSP: the equalizer and Punch on one graph
/// ([SoundGraph]), their presets, Compare, Punch's fine tuning, and the
/// acoustic index.
///
/// Moves reach the player as they happen and config.toml when the finger
/// lifts.
class AudioDspGroup extends StatefulWidget {
  const AudioDspGroup({super.key, required this.deps});

  final SettingsDeps deps;

  @override
  State<AudioDspGroup> createState() => _AudioDspGroupState();
}

class _AudioDspGroupState extends State<AudioDspGroup> {
  SettingsDeps get d => widget.deps;

  late bool _eq;
  late bool _autoAnalyse;

  /// The EQ preset by name; 'Custom' once a band is moved by hand.
  late String _preset;

  /// The file's EQ presets, in file order, 'Custom' (the last curve made by
  /// hand) among them.
  late Map<String, List<double>> _custom;
  final List<double> _gains = List.filled(kEqBands, 0.0);

  late PunchConfig _punch;
  late Map<String, PunchConfig> _ownPunch;

  SoundTool _tool = SoundTool.eq;

  /// Writes on their way to the file: until they land, what is on screen is
  /// newer than what the file says.
  int _writing = 0;
  bool _dragging = false;

  /// Recompute map (once Database → Recompute PCA) is running.
  bool _mapBusy = false;

  // ── the meter ──

  final _meter = ValueNotifier<PunchMeter?>(null);
  final _status = ValueNotifier<String>('');
  final _loudness = PunchLoudness();
  Timer? _poll;
  Duration _rate = Duration.zero;
  bool _asking = false;
  int _reads = 0;

  /// Compare is held: what plays is the plain song.
  bool _comparing = false;

  @override
  void initState() {
    super.initState();
    _read();
    if (!_eq && _punch.enabled) _tool = SoundTool.punch;
    d.config.addListener(_configChanged);
    unawaited(d.library.refreshDspCoverage());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _runMeter();
  }

  @override
  void dispose() {
    d.config.removeListener(_configChanged);
    _poll?.cancel();
    if (_comparing) _applyAll();
    _meter.dispose();
    _status.dispose();
    super.dispose();
  }

  // ── reads ────────────────────────────────────────────────────────────────

  void _read() {
    final cfg = DspConfig.fromToml(d.config.raw['dsp']);
    _eq = cfg.equalizerEnabled;
    _autoAnalyse = cfg.autoAnalyse;
    _custom = Map.of(cfg.customPresets);
    final active = cfg.activePreset;
    _preset =
        active == 'Custom' ||
            kSystemPresets.contains(active) ||
            _custom.containsKey(active)
        ? active
        : 'Flat';
    _gains.setAll(0, eqPresetBands(_preset, _custom));
    _punch = PunchConfig.fromToml(d.config.raw['punch']);
    _ownPunch = Map.of(punchCustomPresets(d.config.raw['punch']));
  }

  /// The Companion's Sound page may move things while this is open.
  void _configChanged() {
    if (!mounted || _writing > 0 || _dragging) return;
    setState(_read);
    _runMeter();
  }

  /// Polls Punch's meter while it is on and this page is in front.
  void _runMeter() {
    final rate = !_punch.enabled || !TickerMode.valuesOf(context).enabled
        ? Duration.zero
        : MediaQuery.disableAnimationsOf(context)
        ? const Duration(milliseconds: 250)
        : const Duration(milliseconds: 45);
    if (rate == _rate) return;
    _rate = rate;
    _poll?.cancel();
    _poll = null;
    if (rate == Duration.zero) {
      _meter.value = null;
      _status.value = '';
      return;
    }
    _poll = Timer.periodic(rate, (_) => unawaited(_readMeter()));
  }

  Future<void> _readMeter() async {
    final life = WidgetsBinding.instance.lifecycleState;
    if (_asking || (life != null && life != AppLifecycleState.resumed)) return;
    _asking = true;
    try {
      final m = await MaianNative.punchMeter(window: _rate);
      if (!mounted || _rate == Duration.zero) return;
      final playing = m != null && m.active;
      if (playing && !_comparing) _loudness.add(m, _punch);
      if (playing || _meter.value != null) {
        _meter.value = playing ? _settle(_meter.value, m) : null;
      }
      // Numbers a few times a second, or they can't be read.
      if (_reads++ % math.max(1, 270 ~/ _rate.inMilliseconds) == 0) {
        _status.value = playing ? _said(m) : 'Play something to see it work.';
      }
    } catch (_) {
      // The next reading will do.
    } finally {
      _asking = false;
    }
  }

  /// A hit shows at once and fades, so a short one can be seen.
  static PunchMeter _settle(PunchMeter? was, PunchMeter m) {
    if (was == null || was.bands.length != m.bands.length) return m;
    double fade(double a, double b) =>
        b.abs() >= a.abs() || a.sign != b.sign && b.abs() > 0.1
        ? b
        : a * 0.55 + b * 0.45;
    return (
      bands: [
        for (var b = 0; b < m.bands.length; b++) fade(was.bands[b], m.bands[b]),
      ],
      levels: m.levels,
      averages: m.averages,
      limiterDb: fade(was.limiterDb, m.limiterDb),
      headroomDb: m.headroomDb,
      active: true,
    );
  }

  static String _said(PunchMeter m) => [
    if (m.headroomDb < -0.05)
      'Turned down ${(-m.headroomDb).toStringAsFixed(1)} dB for headroom',
    m.limiterDb < -0.05
        ? 'Limiter ${m.limiterDb.toStringAsFixed(1)} dB'
        : 'Limiter idle',
  ].join(' · ');

  // ── writes ───────────────────────────────────────────────────────────────

  Future<bool> _write(Map<String, Map<String, Object?>> params) async {
    _writing++;
    try {
      return await d.config.update(params);
    } finally {
      _writing--;
    }
  }

  void _applyEq() => unawaited(
    d.player.value?.backend.setEqGains(
      _eq ? List.of(_gains) : List.filled(kEqBands, 0.0),
    ),
  );

  void _applyAll() {
    _applyEq();
    unawaited(applyPunch(_punch));
  }

  Future<void> _onAutoAnalyse(bool v) async {
    setState(() => _autoAnalyse = v);
    await _write({
      'dsp': {'auto_analyse': v},
    });
  }

  void _onEqualizer(bool v) {
    setState(() {
      _eq = v;
      if (v) _tool = SoundTool.eq;
    });
    _applyEq();
    unawaited(
      _write({
        'dsp': {'equalizer_enabled': v},
      }),
    );
  }

  void _onPunch(bool v) {
    setState(() {
      _punch = _punch.copyWith(enabled: v);
      if (v) _tool = SoundTool.punch;
    });
    _loudness.clear();
    _runMeter();
    _savePunch();
  }

  void _savePunch() {
    unawaited(applyPunch(_punch));
    unawaited(_write({'punch': _punch.toToml()}));
  }

  /// A hand edit of Punch: heard now, saved when the finger lifts.
  void _editPunch(PunchConfig c) {
    _dragging = true;
    setState(() => _punch = c.copyWith(preset: 'Custom'));
    unawaited(applyPunch(_punch));
  }

  void _onMove(SoundHandle h, double v) {
    d.haptics.trigger('eq_drag');
    switch (h.part) {
      case SoundPart.gain:
        _dragging = true;
        setState(() {
          _gains[h.index] = v;
          _preset = 'Custom';
        });
        _applyEq();
      case SoundPart.amount:
        _editPunch(
          _punch.copyWith(amounts: List.of(_punch.amounts)..[h.index] = v),
        );
      case SoundPart.split:
        _editPunch(
          _punch.copyWith(
            crossoversHz: List.of(_punch.crossoversHz)..[h.index] = v,
          ),
        );
    }
  }

  void _onEnd() {
    _dragging = false;
    if (_tool == SoundTool.punch) return _savePunch();
    _saveCurve();
  }

  void _saveCurve() {
    _custom['Custom'] = List.of(_gains);
    unawaited(
      _write({
        'dsp': {'custom_presets': Map.of(_custom), 'active_preset': 'Custom'},
      }),
    );
  }

  /// A tapped handle: type its value.
  Future<void> _onTap(SoundHandle h) async {
    final (title, hint, now, lo, hi) = switch (h.part) {
      SoundPart.gain => (
        soundHz(kEqCentresHz[h.index]),
        'dB',
        _gains[h.index].toStringAsFixed(1),
        kEqMinDb,
        kEqMaxDb,
      ),
      SoundPart.amount => (
        'Punch, ${punchBandNames(_punch.crossoversHz)[h.index]}',
        'dB per dB the band rises',
        _punch.amounts[h.index].toStringAsFixed(2),
        kPunchRanges['amounts']!.$1,
        kPunchRanges['amounts']!.$2,
      ),
      SoundPart.split => (
        'Split ${h.index + 1}',
        'Hz',
        '${_punch.crossoversHz[h.index].round()}',
        kPunchRanges['crossovers_hz']!.$1,
        kPunchRanges['crossovers_hz']!.$2,
      ),
    };
    String n(double v) => v == v.roundToDouble() ? '${v.round()}' : '$v';
    final text = await _ask(
      title: title,
      hint: hint,
      note: 'From ${n(lo)} to ${n(hi)}',
      value: now,
      number: true,
    );
    if (text == null || !mounted) return;
    // "2.3 dB" and "2,3" are numbers too.
    final typed = double.tryParse(
      text
          .replaceAll(RegExp(r'(db|hz|×|x)\s*$', caseSensitive: false), '')
          .replaceAll(',', '.')
          .trim(),
    );
    if (typed == null || !typed.isFinite) {
      notifySettings('That isn’t a number.');
      return;
    }
    final v = typed.clamp(lo, hi).toDouble();
    _onMove(h, switch (h.part) {
      SoundPart.gain => (v * 10).round() / 10,
      SoundPart.amount => (v * 100).round() / 100,
      SoundPart.split => splitWithin(_punch.crossoversHz, h.index, v),
    });
    _onEnd();
  }

  // ── presets ──────────────────────────────────────────────────────────────

  Iterable<String> get _ownEq =>
      (_custom.keys.where((n) => n != 'Custom').toList()..sort());

  void _onEqPreset(String name) {
    setState(() {
      _preset = name;
      _gains.setAll(0, eqPresetBands(name, _custom));
    });
    if (_eq) _applyEq();
    unawaited(
      _write({
        'dsp': {'active_preset': name},
      }),
    );
  }

  void _onPunchPreset(String name) {
    if (name == 'Custom') return;
    setState(() => _punch = _punch.withPreset(name, _ownPunch));
    _loudness.clear();
    _savePunch();
  }

  /// Saves the EQ or Punch, whichever the graph is on, under a typed name.
  Future<void> _savePreset() async {
    final eq = _tool == SoundTool.eq;
    final typed = await _ask(
      title: eq ? 'Save EQ preset' : 'Save Punch preset',
      hint: 'Name',
    );
    final name = typed?.trim();
    if (name == null || !mounted) return;
    if (name.isEmpty) {
      notifySettings('Preset name cannot be empty.');
      return;
    }
    if (eq
        ? name == 'Custom' || kSystemPresets.contains(name)
        : isReservedPunchPreset(name)) {
      notifySettings('Cannot overwrite default presets.');
      return;
    }
    final bool ok;
    if (eq) {
      _custom[name] = List.of(_gains);
      setState(() => _preset = name);
      ok = await _write({
        'dsp': {'custom_presets': Map.of(_custom), 'active_preset': name},
      });
    } else {
      setState(() => _punch = _punch.copyWith(preset: name));
      _ownPunch[name] = _punch;
      ok = await _write({
        'punch': {
          ..._punch.toToml(),
          'custom_presets': punchCustomPresetsToml(_ownPunch),
        },
      });
    }
    if (mounted) setState(() {});
    notifySettings(
      ok ? "Preset '$name' saved." : 'Failed to save preset.',
      problem: !ok,
    );
  }

  Future<void> _deletePreset(String name) async {
    final eq = _tool == SoundTool.eq;
    final ok = await confirmDelete(
      context,
      title: "Delete '$name'?",
      message: eq
          ? 'This EQ preset will be removed.'
          : 'This Punch preset will be removed. What plays stays as it is.',
      confirmLabel: 'Delete',
    );
    if (!ok || !mounted) return;
    final bool saved;
    if (eq) {
      setState(() {
        _custom.remove(name);
        _preset = 'Flat';
        _gains.setAll(0, eqPresetBands('Flat', _custom));
      });
      if (_eq) _applyEq();
      saved = await _write({
        'dsp': {'custom_presets': Map.of(_custom), 'active_preset': 'Flat'},
      });
    } else {
      setState(() {
        _ownPunch.remove(name);
        _punch = _punch.copyWith(preset: 'Custom');
      });
      saved = await _write({
        'punch': {
          ..._punch.toToml(),
          'custom_presets': punchCustomPresetsToml(_ownPunch),
        },
      });
    }
    if (!saved) {
      notifySettings('Failed to delete preset: config not saved');
      return;
    }
    notifySettings("Deleted preset '$name'.");
  }

  Future<String?> _ask({
    required String title,
    required String hint,
    String? note,
    String value = '',
    bool number = false,
  }) => showDialog<String>(
    context: context,
    builder: (_) => _AskDialog(
      title: title,
      hint: hint,
      note: note,
      value: value,
      number: number,
    ),
  );

  // ── Compare ──────────────────────────────────────────────────────────────

  bool get _hasEffect =>
      _punch.enabled || (_eq && _gains.any((g) => g.abs() >= 0.05));

  /// The plain song while the finger is down, as loud as the song with its
  /// effects, or the louder one would always seem the better one.
  void _compare(bool held) {
    if (held == _comparing) return;
    setState(() => _comparing = held);
    if (!held) return _applyAll();
    var db =
        (_eq ? eqLoudnessDb(_gains) : 0.0) +
        (_punch.enabled ? _loudness.db : 0.0);
    // Nothing catches a clipped song after the iPhone's EQ.
    if (Platform.isIOS) db = math.min(db, 0);
    unawaited(applyPunch(_punch.copyWith(enabled: false)));
    unawaited(
      d.player.value?.backend.setEqGains(
        List.filled(kEqBands, db.clamp(kEqMinDb, kEqMaxDb).toDouble()),
      ),
    );
  }

  Future<void> _runAnalysis(DspEntry entry) async {
    await d.library.analysis.run(
      entry,
      notice: (n) {
        if (!mounted) return;
        notifySettings(n.text);
      },
    );
    await d.library.refreshDspCoverage();
  }

  /// M1: `build_acoustic_edges` alone, over the features already stored
  /// (once Settings → Database Management → Recompute PCA).
  Future<void> _recomputeMap() async {
    setState(() => _mapBusy = true);
    try {
      await d.library.rebuildSimilarityGraph(metadata: false);
      notifySettings('Similarity map rebuilt.');
    } catch (e) {
      notifySettings('Map rebuild failed: $e', problem: true);
    } finally {
      if (mounted) setState(() => _mapBusy = false);
    }
  }

  Future<void> _more(BuildContext row) async {
    final pick = await showAnchoredMenu<String>(
      row,
      alignRight: true,
      width: 290,
      items: const [
        AnchoredMenuItem(
          value: 'map',
          label: 'Recompute the map',
          subtitle: 'Redraw similarity from the features you have',
          leading: Icon(Icons.scatter_plot_rounded, size: 20),
        ),
        AnchoredMenuItem(
          value: 'all',
          label: 'Rebuild all',
          subtitle: 'Analyse every track from scratch',
          leading: Icon(Icons.refresh_rounded, size: 20),
        ),
      ],
    );
    if (!mounted) return;
    switch (pick) {
      case 'map':
        unawaited(_recomputeMap());
      case 'all':
        unawaited(_confirmRebuildAll());
    }
  }

  Future<void> _confirmRebuildAll() async {
    final total = d.library.dspTotal;
    final ok = await confirmDelete(
      context,
      title: 'Rebuild Acoustic Index?',
      message:
          'This will purge all existing DSP features and recompute '
          '${total > 0 ? 'all $total tracks' : 'every track'} in your library '
          'from scratch. Depending on library size, this may take a while.\n\n'
          'Your audio files and play counts will NOT be touched.',
      confirmLabel: 'Rebuild All',
    );
    if (!ok || !mounted) return;
    await _runAnalysis(DspEntry.recomputeAll);
  }

  // ── UI ───────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) => GroupBody(
    spacing: 26,
    children: [
      _sound(),
      SettingsSection(
        children: [
          SettingsDisclosure(
            title: 'Punch fine tuning',
            subtitle: defaultTargetPlatform == TargetPlatform.iOS
                ? 'Timing and the limiter'
                : 'Timing, headroom and the limiter',
            anchorIds: const ['audio.punch_tuning'],
            children: [
              SettingsAnchor(
                id: 'audio.punch_tuning',
                child: PunchTuning(
                  config: _punch,
                  onChanged: _editPunch,
                  onEnd: () {
                    _dragging = false;
                    _savePunch();
                  },
                ),
              ),
            ],
          ),
        ],
      ),
      ListenableBuilder(
        listenable: Listenable.merge([d.library, d.library.analysis]),
        builder: (context, _) =>
            _acousticIndex(Theme.of(context).colorScheme.primary),
      ),
    ],
  );

  Widget _sound() {
    final accent = Theme.of(context).colorScheme.primary;
    final eq = _tool == SoundTool.eq;
    final own = eq
        ? (_custom.containsKey(_preset) && _preset != 'Custom' ? _preset : null)
        : (_ownPunch.containsKey(_punch.preset) ? _punch.preset : null);
    final punchPresets = [
      ...kPunchPresets.keys,
      ...(_ownPunch.keys.toList()..sort()),
    ];
    return SettingsSection(
      header: 'Equalizer & Punch',
      info: defaultTargetPlatform == TargetPlatform.iOS
          ? 'The line is the equalizer. The outline is where Punch aims, and '
                'the filled part is what it is lifting as you listen.\n\n'
                'Drag a point or a handle to change it, or tap it to type a '
                'value.\n\n'
                'The bar at the top is what the limiter takes back.'
          : 'The line is the equalizer. The outline is where Punch aims, and '
                'the filled part is what it is lifting as you listen.\n\n'
                'Drag a point or a handle to change it, or tap it to type a '
                'value.\n\n'
                'The small bars at the bottom are how loud each band is now; '
                'the mark on them is its recent average. The bar at the top '
                'is what the output takes back: headroom first, then the '
                'limiter.',
      headerTrailing: eq && _eq && _gains.any((g) => g.abs() >= 0.05)
          ? GestureDetector(
              onTap: () => _onEqPreset('Flat'),
              child: Text(
                'Reset Flat',
                style: TextStyle(
                  color: accent,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            )
          : null,
      children: [
        SettingsAnchor(
          id: 'audio.eq',
          child: SettingsTile.toggle(
            title: '10-band equalizer',
            info: Platform.isIOS
                ? 'Shape the sound to match your headphones or genre. Applies '
                      'to local music and tracks streamed from Companion.'
                : 'Shape the sound to match your headphones or genre.',
            value: _eq,
            onChanged: _onEqualizer,
          ),
        ),
        SettingsAnchor(
          id: 'audio.punch',
          child: SettingsTile.toggle(
            title: 'Punch',
            info: defaultTargetPlatform == TargetPlatform.iOS
                ? 'Makes kicks and bass hit harder. Each part of the sound '
                      'gets extra gain while it rises above its own recent '
                      'level, so hits and drops stand out.\n\n'
                      'Pull a band below the line to soften its hits instead.'
                : 'Makes kicks and bass hit harder. Each part of the sound '
                      'gets extra gain while it rises above its own recent '
                      'level, so hits and drops stand out.\n\n'
                      'A loud song is turned down a little first, so its hits '
                      'have room to rise. Pull a band below the line to soften '
                      'its hits instead.',
            value: _punch.enabled,
            onChanged: _onPunch,
          ),
        ),
        SettingsCustomTile(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SettingsSegmented<SoundTool>(
                value: _tool,
                onChanged: (t) => setState(() => _tool = t),
                options: const [
                  SettingsOption(SoundTool.eq, 'Move the EQ'),
                  SettingsOption(SoundTool.punch, 'Move Punch'),
                ],
              ),
              const SizedBox(height: 10),
              SoundGraph(
                gains: _gains,
                eqOn: _eq,
                punch: _punch,
                tool: _tool,
                meter: _meter,
                onMove: _onMove,
                onEnd: _onEnd,
                onTap: (h) => unawaited(_onTap(h)),
              ),
              const SizedBox(height: 8),
              ValueListenableBuilder(
                valueListenable: _status,
                builder: (context, said, _) => Text(
                  _comparing
                      ? 'Without effects'
                      : (eq ? !_eq : !_punch.enabled)
                      ? 'Turn on ${eq ? 'the equalizer' : 'Punch'} to change '
                            'it here.'
                      : _punch.enabled && said.isNotEmpty
                      ? said
                      : 'Drag a point, or tap it to type a value.',
                  style: SettingsStyle.subtitle(context),
                ),
              ),
            ],
          ),
        ),
        if (_hasEffect) _CompareTile(held: _comparing, onHold: _compare),
        SettingsAnchor(
          id: 'audio.preset',
          child: SettingsPickerTile<String>(
            title: 'EQ preset',
            value: _preset,
            options: [
              for (final n in kSystemPresets) SettingsOption(n, n),
              for (final n in _ownEq) SettingsOption(n, n, subtitle: 'Yours'),
              if (_preset == 'Custom' || _custom.containsKey('Custom'))
                const SettingsOption(
                  'Custom',
                  'Custom',
                  subtitle: 'The last curve you made by hand',
                ),
            ],
            onChanged: _onEqPreset,
          ),
        ),
        SettingsPickerTile<String>(
          title: 'Punch preset',
          value: punchPresets.contains(_punch.preset)
              ? _punch.preset
              : 'Custom',
          options: [
            for (final n in punchPresets)
              SettingsOption(
                n,
                n,
                subtitle: kPunchPresets.containsKey(n) ? null : 'Yours',
              ),
            if (!punchPresets.contains(_punch.preset))
              const SettingsOption('Custom', 'Custom'),
          ],
          onChanged: _onPunchPreset,
        ),
        SettingsTile.action(
          title: eq ? 'Save the EQ as a preset' : 'Save Punch as a preset',
          onTap: _savePreset,
        ),
        if (own != null)
          SettingsTile.action(
            title: "Delete '$own'",
            destructive: true,
            onTap: () => _deletePreset(own),
          ),
      ],
    );
  }

  /// Acoustic Index: DSP feature coverage, the analyser and auto-analysis.
  Widget _acousticIndex(Color accent) {
    final lib = d.library;
    final analysis = lib.analysis;
    final total = lib.dspTotal;
    final missing = lib.dspMissing;
    final analysed = lib.dspAnalysed;
    final ratio = total > 0 ? (analysed / total).clamp(0.0, 1.0) : 0.0;
    final allReady = total > 0 && missing == 0;
    final canRun = lib.canWrite && total > 0;
    VoidCallback? when(VoidCallback f) => canRun ? f : null;

    final badgeText = analysis.running
        ? 'Analysing…'
        : total == 0
        ? 'No Tracks'
        : allReady
        ? 'All Ready'
        : '$missing pending';
    final badgeColor = analysis.running
        ? accent
        : allReady
        ? context.success
        : context.warning;

    return SettingsAnchor(
      id: 'audio.acoustic_index',
      child: SettingsSection(
        header: 'Acoustic index',
        headerTrailing: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            color: badgeColor.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            badgeText,
            style: TextStyle(
              color: badgeColor,
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        info:
            'What your songs sound like, for Auto-Play\'s similarity walks '
            'and the Acoustic Network.',
        children: [
          SettingsCustomTile(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        total == 0
                            ? 'Add tracks to build acoustic features'
                            : '$analysed / $total tracks indexed',
                        style: SettingsStyle.title(context).copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    if (total > 0)
                      Text(
                        '${(ratio * 100).round()}%',
                        style: TextStyle(
                          color: badgeColor,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: analysis.running ? analysis.progress : ratio,
                    minHeight: 5,
                    color: badgeColor,
                    backgroundColor: context.tones.surface2,
                  ),
                ),
                if (analysis.running) ...[
                  const SizedBox(height: 8),
                  Text(
                    analysis.status.isEmpty
                        ? 'Analysing acoustic features…'
                        : analysis.status,
                    style: SettingsStyle.subtitle(context),
                  ),
                ],
              ],
            ),
          ),
          if (analysis.running)
            SettingsTile.action(
              title: 'Cancel analysis',
              destructive: true,
              onTap: analysis.cancel,
            )
          else ...[
            if (missing > 0)
              SettingsTile.action(
                leading: const SettingsIcon(Icons.play_arrow_rounded),
                title: 'Analyse $missing track${missing == 1 ? '' : 's'}',
                onTap: when(() => unawaited(_runAnalysis(DspEntry.settings))),
              ),
            if (analysed > 0)
              Builder(
                builder: (row) => SettingsTile.nav(
                  leading: const SettingsIcon(Icons.more_horiz_rounded),
                  title: 'More',
                  subtitle: 'Recompute the map, rebuild all',
                  onTap: _mapBusy ? null : when(() => _more(row)),
                ),
              ),
            if (_mapBusy)
              const SettingsCustomTile(child: LinearProgressIndicator()),
          ],
          SettingsAnchor(
            id: 'audio.auto_analyse',
            child: SettingsTile.toggle(
              title: 'Auto-analyse new tracks',
              info:
                  'Works out what new songs sound like after scans and downloads.',
              value: _autoAnalyse,
              onChanged: _onAutoAnalyse,
            ),
          ),
        ],
      ),
    );
  }
}

/// "Hold to hear it without": the plain song for as long as it is held.
class _CompareTile extends StatelessWidget {
  const _CompareTile({required this.held, required this.onHold});

  final bool held;
  final ValueChanged<bool> onHold;

  @override
  Widget build(BuildContext context) => RawGestureDetector(
    behavior: HitTestBehavior.opaque,
    gestures: {
      LongPressGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
            // Quick enough to feel like a button, long enough that a
            // scroll that starts here stays a scroll.
            () => LongPressGestureRecognizer(
              duration: const Duration(milliseconds: 120),
            ),
            (r) => r
              ..onLongPressStart = ((_) => onHold(true))
              ..onLongPressEnd = ((_) => onHold(false))
              ..onLongPressCancel = () => onHold(false),
          ),
    },
    child: ColoredBox(
      color: held ? context.tones.surface2 : Colors.transparent,
      child: IgnorePointer(
        child: SettingsTile(
          title: held ? 'Playing without effects' : 'Hold to compare',
          subtitle: 'Hear the song without them, just as loud',
          trailing: Icon(
            Icons.compare_rounded,
            size: 20,
            color: held
                ? Theme.of(context).colorScheme.primary
                : context.tones.dim,
          ),
        ),
      ),
    ),
  );
}

/// Asks for a name or a number.
class _AskDialog extends StatefulWidget {
  const _AskDialog({
    required this.title,
    required this.hint,
    required this.value,
    required this.number,
    this.note,
  });

  final String title, hint, value;
  final String? note;
  final bool number;

  @override
  State<_AskDialog> createState() => _AskDialogState();
}

class _AskDialogState extends State<_AskDialog> {
  late final _text = TextEditingController(text: widget.value)
    ..selection = TextSelection(
      baseOffset: 0,
      extentOffset: widget.value.length,
    );

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: _text,
      autofocus: true,
      maxLength: widget.number ? 12 : 80,
      keyboardType: widget.number
          ? const TextInputType.numberWithOptions(signed: true, decimal: true)
          : TextInputType.text,
      decoration: InputDecoration(
        hintText: widget.hint,
        helperText: widget.note,
        suffixText: widget.number && widget.hint.length < 4
            ? widget.hint
            : null,
        counterText: '',
      ),
      onSubmitted: (v) => Navigator.pop(context, v),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context, _text.text),
        child: Text(widget.number ? 'Set' : 'Save'),
      ),
    ],
  );
}
