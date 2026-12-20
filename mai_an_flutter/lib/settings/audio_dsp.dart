import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../analysis/library_analysis.dart';
import '../core/py_num.dart';
import '../library/library_dialogs.dart' show confirmDelete;
import '../player/dsp.dart';
import '../ui/anchored_menu.dart';
import '../ui/tokens.dart';
import 'settings_kit.dart';
import 'punch_section.dart';
import 'settings_page.dart';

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

/// The names a custom preset may not take (`_on_save_custom_preset`).
const _reserved = [...kSystemPresets, 'Custom'];

/// settings.py `_build_audio_dsp_group` and its handlers: Dynamism, the
/// equalizer switch, system and custom presets, the curve, the sliders and
/// their gain fields, saving, applying and deleting custom presets.
///
/// Flet saves on every drag event of the curve and the sliders; here the
/// gains reach the player as they move and the file when the drag ends
/// (PORT_MAP §7). What is saved is the same: unrounded gains from the curve,
/// one-decimal ones from the sliders and fields.
class AudioDspGroup extends StatefulWidget {
  const AudioDspGroup({super.key, required this.deps});

  final SettingsDeps deps;

  @override
  State<AudioDspGroup> createState() => _AudioDspGroupState();
}

class _AudioDspGroupState extends State<AudioDspGroup> {
  SettingsDeps get d => widget.deps;

  late bool _dynamism;
  late bool _eq;
  late bool _autoAnalyse;

  /// `_eq_preset_type_radio`: "system" or "custom".
  String _type = 'system';
  String _preset = 'Flat';

  /// The file's custom presets, in file order (`dsp.custom_presets`).
  late Map<String, List<double>> _custom;

  /// The bands' centre frequencies (Hz) and gains (dB).
  final List<double> _freqs = kEqCentresHz;
  final List<double> _gains = List.filled(kEqBands, 0.0);
  final double _minDb = kEqMinDb, _maxDb = kEqMaxDb;

  /// `_check_dynamism_availability`.
  bool _dynamismAvailable = true;

  /// Recompute map (once Database → Recompute PCA) is running.
  bool _mapBusy = false;
  String? _dynamismNote;

  final _presetName = TextEditingController();

  @override
  void initState() {
    super.initState();
    final cfg = DspConfig.fromToml(d.config.raw['dsp']);
    _dynamism = cfg.dynamismEnabled;
    _eq = cfg.equalizerEnabled;
    _autoAnalyse = cfg.autoAnalyse;
    _custom = Map.of(cfg.customPresets);
    _refreshPresets(cfg.activePreset);
    _loadGains();
    _checkDynamism();
    unawaited(d.library.refreshDspCoverage());
  }

  @override
  void dispose() {
    _presetName.dispose();
    super.dispose();
  }

  // ── reads ────────────────────────────────────────────────────────────────

  Future<void> _checkDynamism() async {
    final repo = d.library.repository;
    if (repo == null) return;
    try {
      final (total, missing) = await repo.featureCoverage();
      if (!mounted) return;
      setState(() {
        if (total == 0) {
          _dynamismAvailable = false;
          _dynamismNote = '⚠ Library is empty — add tracks first.';
        } else {
          _dynamismAvailable = missing < total;
          _dynamismNote = _dynamismAvailable
              ? null
              : '⚠ $missing track${missing != 1 ? 's' : ''} lack DSP '
                    'features — run Jarvis Analyser first.';
        }
      });
    } catch (e) {
      debugPrint('dynamism availability check failed: $e');
    }
  }

  /// `_update_eq_sliders_from_active_preset`: the active preset's gains
  /// (five-band ones resampled), or zeros.
  void _loadGains() {
    final gains = eqPresetBands(_preset, _custom);
    setState(() => _gains.setAll(0, gains));
  }

  /// `_refresh_eq_presets_dropdown(active_value, set_radio)`.
  void _refreshPresets(String active, {bool setRadio = true}) {
    if (setRadio) {
      _type = kSystemPresets.contains(active) ? 'system' : 'custom';
    }
    final options = _options;
    if (!options.contains(active)) {
      active = _type == 'system' ? 'Flat' : 'Custom';
    }
    _preset = active;
  }

  List<String> get _options => _type == 'system'
      ? kSystemPresets
      : ['Custom', ..._custom.keys.where((n) => n != 'Custom')];

  // ── writes ───────────────────────────────────────────────────────────────

  Future<void> _write(Map<String, Object?> dsp) =>
      d.config.update({'dsp': dsp});

  void _applyAll() {
    final backend = d.player.value?.backend;
    if (backend == null || !_eq) return;
    unawaited(backend.setEqGains(List.of(_gains)));
  }

  Future<void> _onDynamism(bool v) async {
    setState(() => _dynamism = v);
    await _write({'dynamism_enabled': v});
    d.player.value?.reapplyDsp();
  }

  Future<void> _onAutoAnalyse(bool v) async {
    setState(() => _autoAnalyse = v);
    await _write({'auto_analyse': v});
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
    if (mounted) await _checkDynamism();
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

  Future<void> _onEqualizer(bool v) async {
    setState(() => _eq = v);
    await _write({'equalizer_enabled': v});
    final backend = d.player.value?.backend;
    if (backend == null) return;
    unawaited(
      backend.setEqGains(v ? List.of(_gains) : List.filled(kEqBands, 0.0)),
    );
  }

  /// `_on_preset_type_change`.
  Future<void> _onType(String type) async {
    final active = d.config.string('dsp', 'active_preset', 'Flat');
    final String target;
    if (type == 'system') {
      target = kSystemPresets.contains(active) ? active : 'Flat';
    } else {
      target = active == 'Custom' || _custom.containsKey(active)
          ? active
          : 'Custom';
    }
    setState(() {
      _type = type;
      _refreshPresets(target, setRadio: false);
    });
    await _write({'active_preset': _preset});
    _loadGains();
    _applyAll();
  }

  /// `_on_eq_preset_select`.
  Future<void> _onPreset(String name) async {
    setState(() => _preset = name);
    await _write({'active_preset': name});
    _loadGains();
    _applyAll();
  }

  /// A band moved (curve, slider or field): to the player now, and into
  /// the Custom preset (switching to it first).
  void _bandMoved(int i, double stored, double applied) {
    setState(() => _gains[i] = stored);
    if (_eq) {
      final out = List.of(_gains)..[i] = applied;
      unawaited(d.player.value?.backend.setEqGains(out));
    }
    if (_type != 'custom' || _preset != 'Custom') {
      setState(() => _refreshPresets('Custom'));
      unawaited(_write({'active_preset': 'Custom'}));
    }
  }

  /// `_save_current_slider_gains_to_preset(name)`.
  Future<void> _saveGainsAs(String name) async {
    _custom[name] = List.of(_gains);
    await _write({'custom_presets': Map.of(_custom)});
  }

  void _onCurve(int i, double gain) {
    final rounded = pyRound1(gain);
    if (rounded != pyRound1(_gains[i])) d.haptics.trigger('eq_drag');
    // The curve stores what the finger says; the player gets one decimal.
    _bandMoved(i, gain, rounded);
  }

  void _onSlider(int i, double v) {
    final val = pyRound1(v);
    if (_gains[i] != val) d.haptics.trigger('eq_drag');
    _bandMoved(i, val, val);
  }

  /// `_on_gain_text_field_submit`.
  void _onGainField(int i, String text) {
    var s = text.trim();
    if (s.toLowerCase().endsWith('db')) s = s.substring(0, s.length - 2).trim();
    final parsed = double.tryParse(s);
    final val = parsed == null
        ? _gains[i]
        : pyRound1(parsed).clamp(_minDb, _maxDb).toDouble();
    if (_gains[i] == val) {
      setState(() {}); // rewrite the field
      return;
    }
    d.haptics.trigger('eq_drag');
    _bandMoved(i, val, val);
    unawaited(_write({'active_preset': 'Custom'}));
    unawaited(_saveGainsAs('Custom'));
  }

  /// `_on_save_custom_preset`.
  Future<void> _savePreset() async {
    final name = _presetName.text.trim();
    if (name.isEmpty) {
      notifySettings('Preset name cannot be empty.');
      return;
    }
    if (_reserved.contains(name)) {
      notifySettings('Cannot overwrite default presets.');
      return;
    }
    await _saveGainsAs(name);
    await _write({'active_preset': name});
    if (!mounted) return;
    setState(() {
      _refreshPresets(name);
      _presetName.clear();
    });
    notifySettings("Preset '$name' saved successfully.");
  }

  /// `_apply_custom_preset`.
  Future<void> _applyPreset(String name) async {
    await _write({'active_preset': name});
    if (!mounted) return;
    setState(() => _refreshPresets(name));
    _loadGains();
    _applyAll();
    notifySettings("Applied custom preset '$name'.");
  }

  /// `_delete_custom_preset`, after asking.
  Future<void> _deletePreset(String name) async {
    final ok = await confirmDelete(
      context,
      title: "Delete '$name'?",
      message: 'This custom EQ preset will be removed.',
      confirmLabel: 'Delete',
    );
    if (!ok || !mounted) return;
    await _removePreset(name);
  }

  Future<void> _removePreset(String name) async {
    _custom.remove(name);
    final active = d.config.string('dsp', 'active_preset', 'Flat');
    final next = active == name ? 'Flat' : active;
    final ok = await d.config.update({
      'dsp': {'custom_presets': Map.of(_custom), 'active_preset': next},
    });
    if (!mounted) return;
    if (!ok) {
      notifySettings('Failed to delete preset: config not saved');
      return;
    }
    setState(() => _refreshPresets(next));
    _loadGains();
    _applyAll();
    notifySettings("Deleted preset '$name'.");
  }

  // ── UI ───────────────────────────────────────────────────────────────────

  static String _freqLabel(double f) => f >= 1000
      ? (f % 1000 != 0
            ? '${(f / 1000).toStringAsFixed(1)} kHz'
            : '${(f / 1000).truncate()} kHz')
      : '${f.truncate()} Hz';

  /// Python's `f"{g:+.1f}"`.
  static String _signed(double g) {
    final s = g.toStringAsFixed(1);
    return s.startsWith('-') ? s : '+$s';
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final custom = _type == 'custom';
    final customNames = _custom.keys.where((n) => n != 'Custom').toList()
      ..sort();
    final hasNonZero = _gains.any((g) => g.abs() >= 0.05);

    return GroupBody(
      spacing: 26,
      children: [
        ListenableBuilder(
          listenable: Listenable.merge([d.library, d.library.analysis]),
          builder: (context, _) => _acousticIndex(accent),
        ),
        _BoostListener(
          deps: d,
          builder: (boost) => SettingsSection(
            header: 'Dynamic Punchiness',
            footer: _dynamismNote,
            children: [
              SettingsAnchor(
                id: 'audio.dynamism',
                child: SettingsTile.toggle(
                  title: 'Enable Dynamism Enhancement',
                  // M6: the boost read-out, once a row of its own.
                  subtitle: _dynamism && boost > 0
                      ? '+${boost.toStringAsFixed(1)} dB on this track'
                      : null,
                  info:
                      'Automatically boosts output gain from track energy and '
                      'beat strength.',
                  value: _dynamism,
                  onChanged: _dynamismAvailable ? _onDynamism : null,
                ),
              ),
            ],
          ),
        ),
        PunchSection(deps: d),
        SettingsSection(
          header: 'Equalizer',
          info: Platform.isIOS
              ? 'Applies to local music and tracks streamed from Companion.'
              : null,
          headerTrailing: _eq && hasNonZero
              ? GestureDetector(
                  onTap: () => _onPreset('Flat'),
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
                title: 'Enable 10-Band Equalizer',
                info:
                    'Shape frequency bands to match your headphones or genre.',
                value: _eq,
                onChanged: _onEqualizer,
              ),
            ),
            SettingsCustomTile(
              child: SettingsSegmented<String>(
                value: _type,
                onChanged: _onType,
                options: const [
                  SettingsOption('system', 'System Presets'),
                  SettingsOption('custom', 'Custom Presets'),
                ],
              ),
            ),
            SettingsAnchor(
              id: 'audio.preset',
              child: SettingsPickerTile<String>(
                title: 'Preset',
                value: _preset,
                options: [for (final n in _options) SettingsOption(n, n)],
                onChanged: _onPreset,
              ),
            ),
            SettingsCustomTile(child: _bands(accent)),
            if (custom) ...[
              SettingsCustomTile(
                child: TextField(
                  controller: _presetName,
                  style: TextStyle(color: context.tones.text, fontSize: 14),
                  decoration: InputDecoration(
                    hintText: 'Save Custom Preset',
                    hintStyle: TextStyle(
                      color: context.tones.textTertiary,
                      fontSize: 14,
                    ),
                    filled: true,
                    fillColor: context.tones.surface2,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 11,
                    ),
                    enabledBorder: _border(context.tones.edge),
                    focusedBorder: _border(accent, 1.3),
                    border: _border(context.tones.edge),
                  ),
                  onSubmitted: (_) => _savePreset(),
                ),
              ),
              SettingsTile.action(title: 'Save Preset', onTap: _savePreset),
            ],
          ],
        ),
        if (custom && customNames.isNotEmpty)
          SettingsSection(
            header: 'Saved Custom Presets',
            children: [
              for (final name in customNames)
                SettingsTile(
                  leading: const SettingsIcon(Icons.equalizer_rounded),
                  title: name,
                  titleColor: name == _preset ? accent : null,
                  subtitle: '[${_custom[name]!.map(_signed).join(', ')}] dB',
                  onTap: () => _applyPreset(name),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (name == _preset)
                        Icon(Icons.check_rounded, color: accent, size: 20),
                      IconButton(
                        icon: const Icon(
                          Icons.delete_outline_rounded,
                          size: 20,
                        ),
                        color: context.danger,
                        tooltip: 'Delete Preset',
                        onPressed: () => _deletePreset(name),
                      ),
                    ],
                  ),
                ),
            ],
          ),
      ],
    );
  }

  static OutlineInputBorder _border(Color c, [double width = 1.0]) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(Tokens.radiusControl),
        borderSide: BorderSide(color: c, width: width),
      );

  /// The curve over a slider and gain field per band.
  Widget _bands(Color accent) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      EqCurve(
        freqs: _freqs,
        gains: _gains,
        minDb: _minDb,
        maxDb: _maxDb,
        enabled: _eq,
        onChanged: _onCurve,
        onEnd: () => _saveGainsAs('Custom'),
      ),
      const SizedBox(height: 16),
      for (var i = 0; i < _gains.length; i++)
        Padding(
          padding: EdgeInsets.only(bottom: i == _gains.length - 1 ? 0 : 10),
          child: Row(
            children: [
              SizedBox(
                width: 56,
                child: Text(
                  _freqLabel(_freqs[i]),
                  style: TextStyle(
                    color: context.tones.dim,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              Expanded(
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    activeTrackColor: _eq ? accent : context.tones.dim,
                    inactiveTrackColor: context.tones.surfaceElevated,
                    thumbColor: _eq ? context.tones.text : context.tones.dim,
                    trackHeight: 4,
                  ),
                  child: Slider(
                    min: _minDb,
                    max: _maxDb,
                    divisions: ((_maxDb - _minDb) * 2).toInt(),
                    value: _gains[i].clamp(_minDb, _maxDb).toDouble(),
                    onChanged: _eq ? (v) => _onSlider(i, v) : null,
                    onChangeEnd: _eq ? (_) => _saveGainsAs('Custom') : null,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              _GainField(
                key: ValueKey('gain$i'),
                text: '${_signed(_gains[i])} dB',
                enabled: _eq,
                onSubmit: (t) => _onGainField(i, t),
              ),
            ],
          ),
        ),
    ],
  );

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
        header: 'Acoustic Index',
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
            'Powers Auto-Play similarity walks, Dynamic Punchiness, and '
            'Acoustic Network.',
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
              title: 'Cancel Analysis',
              destructive: true,
              onTap: analysis.cancel,
            )
          else ...[
            if (missing > 0)
              SettingsTile.action(
                leading: const SettingsIcon(Icons.play_arrow_rounded),
                title: 'Analyse $missing Track${missing == 1 ? '' : 's'}',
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
              info: 'Computes DSP features after scans and downloads.',
              value: _autoAnalyse,
              onChanged: _onAutoAnalyse,
            ),
          ),
        ],
      ),
    );
  }
}

/// Rebuilds with Dynamism's boost for the playing track (0 with no
/// player), `update_loudness_boost`.
class _BoostListener extends StatelessWidget {
  const _BoostListener({required this.deps, required this.builder});

  final SettingsDeps deps;
  final Widget Function(double boost) builder;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: deps.player,
    builder: (context, player, _) => player == null
        ? builder(0)
        : ValueListenableBuilder(
            valueListenable: player.loudnessBoost,
            builder: (context, boost, _) => builder(boost),
          ),
  );
}

/// A band's "+0.0 dB" field: submitted on enter or when focus leaves.
class _GainField extends StatefulWidget {
  const _GainField({
    super.key,
    required this.text,
    required this.enabled,
    required this.onSubmit,
  });

  final String text;
  final bool enabled;
  final ValueChanged<String> onSubmit;

  @override
  State<_GainField> createState() => _GainFieldState();
}

class _GainFieldState extends State<_GainField> {
  late final _c = TextEditingController(text: widget.text);
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) widget.onSubmit(_c.text);
    });
  }

  @override
  void didUpdateWidget(_GainField old) {
    super.didUpdateWidget(old);
    if (!_focus.hasFocus && _c.text != widget.text) _c.text = widget.text;
  }

  @override
  void dispose() {
    _c.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 72,
    height: 32,
    child: TextField(
      controller: _c,
      focusNode: _focus,
      enabled: widget.enabled,
      textAlign: TextAlign.right,
      style: TextStyle(
        color: context.tones.text,
        fontSize: 11,
        fontWeight: FontWeight.w700,
        fontFeatures: [FontFeature.tabularFigures()],
      ),
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: context.tones.surface2,
        contentPadding: const EdgeInsets.symmetric(vertical: 7, horizontal: 8),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: context.tones.edge),
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: context.tones.edge),
        ),
      ),
      onSubmitted: widget.onSubmit,
    ),
  );
}

/// settings.py `EqualizerCurve`: the bands as a smooth curve over a dB
/// grid. A drag moves the node nearest the finger (within 35 px), a tap the
/// band nearest in x (within 45 px).
class EqCurve extends StatefulWidget {
  const EqCurve({
    super.key,
    required this.freqs,
    required this.gains,
    required this.minDb,
    required this.maxDb,
    required this.enabled,
    required this.onChanged,
    required this.onEnd,
  });

  final List<double> freqs, gains;
  final double minDb, maxDb;
  final bool enabled;
  final void Function(int band, double gain) onChanged;
  final VoidCallback onEnd;

  @override
  State<EqCurve> createState() => _EqCurveState();
}

class _EqCurveState extends State<EqCurve> {
  int? _active;
  Size _size = Size.zero;

  _EqGeometry get _geo =>
      _EqGeometry(_size, widget.freqs.length, widget.minDb, widget.maxDb);

  void _tap(Offset p) {
    if (!widget.enabled) return;
    int? best;
    var bestDx = double.infinity;
    for (var i = 0; i < widget.freqs.length; i++) {
      final dx = (p.dx - _geo.x(i)).abs();
      if (dx < bestDx) {
        bestDx = dx;
        best = i;
      }
    }
    if (best != null && bestDx < 45) {
      widget.onChanged(best, _geo.gainAt(p.dy));
      widget.onEnd();
    }
  }

  void _start(Offset p) {
    if (!widget.enabled) return;
    _active = null;
    var best = double.infinity;
    for (var i = 0; i < widget.freqs.length; i++) {
      final dist = (p - Offset(_geo.x(i), _geo.y(widget.gains[i]))).distance;
      if (dist < best && dist < 35) {
        best = dist;
        _active = i;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Container(
      height: 196,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF141416), Color(0xFF0A0A0C)],
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.tones.edge),
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          _size = box.biggest;
          return GestureDetector(
            onTapDown: (e) => _tap(e.localPosition),
            onPanStart: (e) => _start(e.localPosition),
            onPanUpdate: (e) {
              final i = _active;
              if (!widget.enabled || i == null) return;
              widget.onChanged(i, _geo.gainAt(e.localPosition.dy));
            },
            onPanEnd: (_) {
              if (_active != null) widget.onEnd();
              _active = null;
            },
            child: CustomPaint(
              size: _size,
              painter: _EqPainter(
                geo: _geo,
                gains: widget.gains,
                freqs: widget.freqs,
                color: widget.enabled
                    ? accent
                    : Colors.white.withValues(alpha: 0.3),
                fillOpacity: widget.enabled ? 0.18 : 0.05,
              ),
            ),
          );
        },
      ),
    );
  }
}

class _EqGeometry {
  _EqGeometry(this.size, this.n, this.minDb, this.maxDb);

  final Size size;
  final int n;
  final double minDb, maxDb;

  static const _mx = 40.0, _my = 25.0;

  double x(int i) =>
      n <= 1 ? size.width / 2 : _mx + i * (size.width - 2 * _mx) / (n - 1);

  double y(double gain) =>
      size.height -
      _my -
      (gain - minDb) / (maxDb - minDb) * (size.height - 2 * _my);

  double gainAt(double y) {
    final g =
        minDb +
        (size.height - _my - y) / (size.height - 2 * _my) * (maxDb - minDb);
    return math.max(minDb, math.min(maxDb, g));
  }
}

class _EqPainter extends CustomPainter {
  _EqPainter({
    required this.geo,
    required this.gains,
    required this.freqs,
    required this.color,
    required this.fillOpacity,
  }) : _snapshot = List.of(gains);

  final _EqGeometry geo;
  final List<double> gains, freqs;
  final List<double> _snapshot;
  final Color color;
  final double fillOpacity;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final faint = Colors.white.withValues(alpha: 0.06);
    final center = geo.y(0);
    canvas.drawLine(
      Offset(0, center),
      Offset(w, center),
      Paint()..color = Colors.white.withValues(alpha: 0.12),
    );
    for (final db in [10.0, -10.0]) {
      final y = geo.y(db);
      for (var x = 0.0; x < w; x += 8) {
        canvas.drawLine(
          Offset(x, y),
          Offset(math.min(x + 4, w), y),
          Paint()..color = faint,
        );
      }
    }
    void label(
      String text,
      double x,
      double y, {
      double alpha = 0.4,
      bool centred = false,
    }) {
      final tp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            color: Colors.white.withValues(alpha: alpha),
            fontSize: 9,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(centred ? x - tp.width / 2 : x, y));
    }

    label('+10 dB', 5, geo.y(10) - 12);
    label('0 dB', 5, center - 12);
    label('-10 dB', 5, geo.y(-10) - 12);

    final pts = [
      for (var i = 0; i < _snapshot.length; i++)
        Offset(geo.x(i), geo.y(_snapshot[i])),
    ];
    if (pts.isEmpty) return;
    Path curve(Path p) {
      for (var i = 0; i < pts.length - 1; i++) {
        final p0 = pts[i], p1 = pts[i + 1];
        final cx = p0.dx + (p1.dx - p0.dx) / 2;
        p.cubicTo(cx, p0.dy, cx, p1.dy, p1.dx, p1.dy);
      }
      return p;
    }

    final fill =
        curve(
            Path()
              ..moveTo(pts.first.dx, center)
              ..lineTo(pts.first.dx, pts.first.dy),
          )
          ..lineTo(pts.last.dx, center)
          ..close();
    canvas.drawPath(
      fill,
      Paint()..color = color.withValues(alpha: fillOpacity),
    );
    canvas.drawPath(
      curve(Path()..moveTo(pts.first.dx, pts.first.dy)),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..isAntiAlias = true,
    );
    for (var i = 0; i < pts.length; i++) {
      canvas.drawCircle(pts[i], 5, Paint()..color = color);
      canvas.drawCircle(pts[i], 1.5, Paint()..color = Colors.black);
      final f = i < freqs.length ? freqs[i] : 0.0;
      label(
        f >= 1000
            ? '${f % 1000 == 0 ? (f ~/ 1000) : (f / 1000).toStringAsFixed(1)}k'
            : '${f.truncate()}',
        pts[i].dx,
        size.height - 18,
        alpha: 0.5,
        centred: true,
      );
    }
  }

  @override
  bool shouldRepaint(_EqPainter old) =>
      old.color != color ||
      old.fillOpacity != fillOpacity ||
      old.geo.size != geo.size ||
      !listEquals(old._snapshot, _snapshot);
}
