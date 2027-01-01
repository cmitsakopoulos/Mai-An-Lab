import 'dart:async';

import 'package:flutter/material.dart';

import 'package:mai_an_core/shared_settings.dart' show SharedSetting;

import '../assistant/llm_engine.dart';
import '../assistant/personality_presets.dart';
import '../ui/tokens.dart';
import 'settings_kit.dart';
import 'settings_page.dart';

/// settings.py `_build_assistant_group`, `_save_assistant_settings`,
/// `_test_assistant_connection_async`, and `_refresh_gemini_models`.
///
/// The switch, provider and pickers apply at once; typed values (the API
/// key, the local server, the directive) each have a Save row.
class AssistantSettingsGroup extends StatefulWidget {
  const AssistantSettingsGroup({
    super.key,
    required this.deps,
    this.engineFactory,
    this.listModels,
  });

  final SettingsDeps deps;

  /// Optional test overrides for Test Connection and Gemini model refresh.
  final LlmEngine Function({
    required String provider,
    required String apiKey,
    required String model,
    required String ollamaEndpoint,
    required String ollamaModel,
  })?
  engineFactory;
  final Future<List<GeminiModel>> Function(String apiKey)? listModels;

  @override
  State<AssistantSettingsGroup> createState() => _AssistantSettingsGroupState();
}

class _AssistantSettingsGroupState extends State<AssistantSettingsGroup> {
  static const _researchModeOptions = [
    (
      'hybrid',
      'Smart hybrid',
      'Web snippets + training weights (Recommended, free)',
    ),
    ('weights', 'Training weights only', 'Model memory only — fast, 100% free'),
    ('web_snippets', 'Web search snippets', 'Live DuckDuckGo Lite lookups'),
    (
      'google_grounding',
      'Google Search grounding',
      'Native Google Search (requires paid API project)',
    ),
  ];

  static const _personalityPresets = kPersonalityPresets;

  late bool _llmEnabled;

  /// `appearance.show_jarvis` (M5: was Appearance → Assistant).
  late bool _showJarvis;
  late String _provider;
  late String _model;
  late String _researchMode;
  late List<(String, String)> _modelOptions;
  final _apiKey = TextEditingController();
  final _ollamaUrl = TextEditingController();
  final _ollamaModel = TextEditingController();
  final _personality = TextEditingController();

  /// The typed values as last saved.
  late String _baseKey, _baseUrl, _baseOllamaModel, _basePersonality;
  bool _loadingModels = false;
  bool _testing = false;

  /// What's wrong with the key, under its field.
  String? _keyError;

  SettingsDeps get d => widget.deps;

  @override
  void initState() {
    super.initState();
    _loadFromConfig();
    _apiKey.addListener(_changed);
    _ollamaUrl.addListener(_changed);
    _ollamaModel.addListener(_changed);
    _personality.addListener(_changed);
    d.config.addListener(_fromElsewhere);
  }

  /// What is shared may be chosen on another device while this page is open.
  void _fromElsewhere() {
    final a = d.config.config.assistant;
    final model = a.geminiModel.isEmpty ? defaultGeminiModel : a.geminiModel;
    if (!mounted ||
        (_llmEnabled == a.llmEnabled &&
            _model == model &&
            _basePersonality == a.personalityPrompt)) {
      return;
    }
    setState(() {
      _llmEnabled = a.llmEnabled;
      _ensureModelOption(_model = model);
      // Not over what is being typed.
      final typing = _personalityDirty;
      _basePersonality = a.personalityPrompt;
      if (!typing) _personality.text = _basePersonality;
    });
  }

  void _loadFromConfig() {
    final a = d.config.config.assistant;
    _llmEnabled = a.llmEnabled;
    _showJarvis = d.config.config.showJarvis;
    _provider = a.llmProvider.isEmpty ? 'gemini' : a.llmProvider;
    _model = a.geminiModel.isEmpty ? defaultGeminiModel : a.geminiModel;
    _researchMode = a.researchMode.isEmpty ? 'hybrid' : a.researchMode;
    _apiKey.text = _baseKey = a.geminiApiKey;
    _ollamaUrl.text = _baseUrl = a.ollamaEndpoint.isEmpty
        ? defaultOllamaEndpoint
        : a.ollamaEndpoint;
    _ollamaModel.text = _baseOllamaModel = a.ollamaModel.isEmpty
        ? defaultOllamaModel
        : a.ollamaModel;
    _personality.text = _basePersonality = a.personalityPrompt;
    _modelOptions = [
      (defaultGeminiModel, '$defaultGeminiModel (default)'),
      ('gemini-3.5-flash', 'gemini-3.5-flash'),
    ];
    _ensureModelOption(_model);
  }

  void _ensureModelOption(String modelId, [String note = '']) {
    if (modelId.isEmpty || _modelOptions.any((o) => o.$1 == modelId)) return;
    _modelOptions = [..._modelOptions, (modelId, '$modelId$note')];
  }

  bool get _keyDirty => _apiKey.text.trim() != _baseKey.trim();
  bool get _serverDirty =>
      _ollamaUrl.text.trim() != _baseUrl.trim() ||
      _ollamaModel.text.trim() != _baseOllamaModel.trim();
  bool get _personalityDirty =>
      _personality.text.trim() != _basePersonality.trim();

  void _changed() => setState(() {
    if (_apiKey.text.trim().isNotEmpty) _keyError = null;
  });

  @override
  void dispose() {
    d.config.removeListener(_fromElsewhere);
    _apiKey.dispose();
    _ollamaUrl.dispose();
    _ollamaModel.dispose();
    _personality.dispose();
    super.dispose();
  }

  Future<void> _write(Map<String, Object?> assistant) =>
      d.config.update({'assistant': assistant});

  Future<void> _onEnabled(bool v) async {
    setState(() => _llmEnabled = v);
    d.shared?.changing(SharedSetting.jarvis);
    await _write({'llm_enabled': v});
  }

  Future<void> _onShowJarvis(bool v) async {
    setState(() => _showJarvis = v);
    await d.config.update({
      'appearance': {'show_jarvis': v},
    });
  }

  Future<void> _onProvider(String v) async {
    setState(() => _provider = v);
    await _write({'llm_provider': v});
  }

  Future<void> _onModel(String v) async {
    setState(() => _model = v);
    d.shared?.changing(SharedSetting.jarvisModel);
    await _write({'gemini_model': v});
  }

  Future<void> _onResearchMode(String v) async {
    setState(() => _researchMode = v);
    await _write({'research_mode': v});
  }

  Future<void> _saveKey() async {
    final key = _apiKey.text.trim();
    await _write({'gemini_api_key': key});
    if (!mounted) return;
    setState(() => _baseKey = key);
    notifySettings('Gemini API key saved.');
  }

  Future<void> _saveServer() async {
    final url = _ollamaUrl.text.trim().isEmpty
        ? defaultOllamaEndpoint
        : _ollamaUrl.text.trim();
    final model = _ollamaModel.text.trim().isEmpty
        ? defaultOllamaModel
        : _ollamaModel.text.trim();
    await _write({'ollama_endpoint': url, 'ollama_model': model});
    if (!mounted) return;
    setState(() {
      _baseUrl = _ollamaUrl.text = url;
      _baseOllamaModel = _ollamaModel.text = model;
    });
    notifySettings('Local server saved.');
  }

  Future<void> _savePersonality() async {
    final text = _personality.text.trim();
    d.shared?.changing(SharedSetting.jarvisInstructions);
    await _write({'personality_prompt': text});
    if (!mounted) return;
    setState(() => _basePersonality = text);
    notifySettings('Instructions saved.');
  }

  Future<void> _refreshModels({bool announce = true}) async {
    final key = _apiKey.text.trim();
    if (key.isEmpty) {
      if (announce && mounted) {
        setState(() => _keyError = 'Enter your Gemini API key first');
      }
      return;
    }
    setState(() => _loadingModels = true);
    try {
      final listFn = widget.listModels ?? listGeminiModels;
      final models = await listFn(key);
      if (!mounted) return;
      if (models.isEmpty) return;
      final current = _model.isEmpty ? defaultGeminiModel : _model;
      _modelOptions = [
        for (final m in models)
          (m.id, m.id == defaultGeminiModel ? '${m.id} (default)' : m.id),
      ];
      _ensureModelOption(current, ' (not offered for this key)');
      setState(() => _model = current);
      if (announce) {
        notifySettings('${models.length} Gemini models available.');
      }
    } catch (exc) {
      if (announce && mounted) {
        notifySettings("Couldn't load Gemini models: $exc", problem: true);
      }
    } finally {
      if (mounted) setState(() => _loadingModels = false);
    }
  }

  Future<void> _testConnection() async {
    if (_testing) return;
    final provider = _provider.isEmpty ? 'gemini' : _provider;
    final factory =
        widget.engineFactory ??
        ({
          required String provider,
          required String apiKey,
          required String model,
          required String ollamaEndpoint,
          required String ollamaModel,
        }) => LlmEngine(
          provider: provider,
          apiKey: apiKey,
          model: model,
          ollamaEndpoint: ollamaEndpoint,
          ollamaModel: ollamaModel,
        );
    final engine = factory(
      provider: provider,
      apiKey: _apiKey.text.trim(),
      model: _model.isEmpty ? defaultGeminiModel : _model,
      ollamaEndpoint: _ollamaUrl.text.trim().isEmpty
          ? defaultOllamaEndpoint
          : _ollamaUrl.text.trim(),
      ollamaModel: _ollamaModel.text.trim().isEmpty
          ? defaultOllamaModel
          : _ollamaModel.text.trim(),
    );
    if (!engine.isConfigured) {
      setState(() => _keyError = 'Enter your API key first');
      return;
    }
    setState(() => _testing = true);
    try {
      final res = await engine.chatCompletion([
        {'role': 'user', 'content': 'Reply with the single word: OK'},
      ]);
      if (!mounted) return;
      if (res.success) {
        notifySettings('✓ $provider connection OK.');
        if (provider == 'gemini') {
          await _refreshModels(announce: false);
        }
      } else {
        notifySettings('✗ Connection failed: ${res.errorMessage}');
      }
    } catch (exc) {
      if (mounted) {
        notifySettings('✗ Connection failed: $exc', problem: true);
      }
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  static final _researchOptions = [
    for (final (id, title, subtitle) in _researchModeOptions)
      SettingsOption(id, title, subtitle: subtitle),
  ];

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final isGemini = _provider.toLowerCase() == 'gemini';
    final spinner = SizedBox(
      width: 18,
      height: 18,
      child: CircularProgressIndicator(strokeWidth: 2, color: accent),
    );

    return GroupBody(
      spacing: 26,
      children: [
        SettingsSection(
          header: 'Jarvis',
          children: [
            SettingsAnchor(
              id: 'assistant.enable',
              child: SettingsTile.toggle(
                title: 'Jarvis',
                across: (
                  key: SharedSetting.jarvis.key,
                  value: _llmEnabled ? 'on' : 'off',
                ),
                subtitle: 'Chat, playlist ideas and library insights',
                value: _llmEnabled,
                onChanged: _onEnabled,
              ),
            ),
            SettingsAnchor(
              id: 'assistant.jarvis_tab',
              child: SettingsTile.toggle(
                title: 'Show Jarvis in the Hub',
                value: _showJarvis,
                onChanged: _onShowJarvis,
              ),
            ),
            SettingsAnchor(
              id: 'assistant.provider',
              child: SettingsSegmentedTile<String>(
                title: 'AI provider',
                inline: false,
                value: isGemini ? 'gemini' : 'ollama',
                onChanged: _onProvider,
                options: const [
                  SettingsOption(
                    'gemini',
                    'Google Gemini',
                    icon: Icons.auto_awesome_rounded,
                  ),
                  SettingsOption(
                    'ollama',
                    'Local server',
                    icon: Icons.dns_rounded,
                  ),
                ],
              ),
            ),
          ],
        ),
        if (isGemini)
          SettingsAnchor(
            id: 'assistant.api_key',
            child: SettingsSection(
              header: 'Gemini connection',
              info:
                  'Free-tier API keys can be generated at aistudio.google.com '
                  'with no credit card.',
              children: [
                SettingsCustomTile(
                  child: ModernTextField(
                    fieldKey: const ValueKey('gemini_api_key'),
                    label: 'Gemini API key',
                    controller: _apiKey,
                    hint: 'Paste your key from aistudio.google.com',
                    obscureToggle: true,
                    error: _keyError,
                  ),
                ),
                SettingsTile.action(
                  leading: const SettingsIcon(Icons.key_rounded),
                  title: 'Save API key',
                  onTap: _keyDirty ? _saveKey : null,
                ),
                SettingsAnchor(
                  id: 'assistant.model',
                  child: SettingsPickerTile<String>(
                    title: 'Gemini model',
                    across: (
                      key: SharedSetting.jarvisModel.key,
                      wire: (m) => m == defaultGeminiModel ? '' : m,
                    ),
                    value: _model,
                    options: [
                      for (final (id, label) in _modelOptions)
                        SettingsOption(id, label),
                    ],
                    onChanged: _onModel,
                  ),
                ),
                SettingsTile(
                  leading: const SettingsIcon(Icons.refresh_rounded),
                  title: 'Load available models',
                  subtitle: 'The models your key can use',
                  trailing: _loadingModels ? spinner : null,
                  onTap: _loadingModels
                      ? null
                      : () => unawaited(_refreshModels()),
                ),
                SettingsAnchor(
                  id: 'assistant.research',
                  child: SettingsPickerTile<String>(
                    title: 'Web research',
                    subtitle: 'How Jarvis looks up artists and genres',
                    value: _researchMode,
                    options: _researchOptions,
                    onChanged: _onResearchMode,
                  ),
                ),
                _testRow(spinner),
              ],
            ),
          )
        else
          SettingsSection(
            header: 'Local server (Ollama / LM Studio)',
            children: [
              SettingsCustomTile(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ModernTextField(
                      label: 'Server address',
                      controller: _ollamaUrl,
                      hint: defaultOllamaEndpoint,
                    ),
                    const SizedBox(height: 14),
                    ModernTextField(
                      label: 'Model name',
                      controller: _ollamaModel,
                      hint: defaultOllamaModel,
                    ),
                  ],
                ),
              ),
              SettingsTile.action(
                leading: const SettingsIcon(Icons.save_rounded),
                title: 'Save server',
                onTap: _serverDirty ? _saveServer : null,
              ),
              _testRow(spinner),
            ],
          ),
        SettingsAnchor(
          id: 'assistant.directive',
          child: SettingsSection(
            header: 'Instructions',
            info:
                'Customize how Jarvis addresses you, speaks, or behaves. '
                'Standard tool-calling directives remain active.',
            children: [
              SettingsCustomTile(
                title: 'Instructions for Jarvis',
                across: (
                  key: SharedSetting.jarvisInstructions.key,
                  value: _basePersonality.trim(),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ModernTextField(
                      label: '',
                      controller: _personality,
                      minLines: 3,
                      maxLines: 6,
                      hint:
                          "You are Jarvis, a concise, sophisticated AI "
                          "assistant embedded in the Mai An Lab high-fidelity "
                          "music app. Address the user as 'sir'.",
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final (label, text, muted) in _personalityPresets)
                          _PresetChip(
                            label: label,
                            selected:
                                !muted && _personality.text.trim() == text,
                            muted: muted,
                            accent: accent,
                            onTap: () => _personality.text = text,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              SettingsTile.action(
                leading: const SettingsIcon(Icons.save_rounded),
                title: 'Save instructions',
                onTap: _personalityDirty ? _savePersonality : null,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _testRow(Widget spinner) => SettingsTile(
    leading: const SettingsIcon(Icons.wifi_tethering_rounded),
    title: _testing ? 'Testing…' : 'Test connection',
    subtitle: 'Uses what is typed above, saved or not',
    trailing: _testing ? spinner : null,
    onTap: _testing ? null : () => unawaited(_testConnection()),
  );
}

class _PresetChip extends StatelessWidget {
  const _PresetChip({
    required this.label,
    required this.selected,
    required this.muted,
    required this.accent,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final bool muted;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg = selected
        ? accent
        : muted
        ? context.tones.dim
        : context.tones.text;
    final bg = selected
        ? accent.withValues(alpha: 0.18)
        : context.tones.surface2;
    final border = selected
        ? context.tones.tintEdge(accent)
        : context.tones.edge;
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: border),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: fg,
              fontSize: 12,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}
