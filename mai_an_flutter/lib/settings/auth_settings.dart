import 'package:flutter/material.dart';

import '../sources/source_config.dart';
import '../ui/tokens.dart';
import 'settings_kit.dart';
import 'settings_page.dart';

/// Port of `StreamripApp/ui/views/settings.py` `_build_auth_group` and
/// `_save_account_credentials`. Each source is its own form with its own
/// Save row; the session-token switch applies at once.
class AuthGroup extends StatefulWidget {
  const AuthGroup({super.key, required this.deps});

  final SettingsDeps deps;

  @override
  State<AuthGroup> createState() => _AuthGroupState();
}

class _AuthGroupState extends State<AuthGroup> {
  final _uid = TextEditingController();
  final _token = TextEditingController();
  final _appId = TextEditingController();
  final _appSecret = TextEditingController();
  final _arl = TextEditingController();
  final _slskUser = TextEditingController();
  final _slskPass = TextEditingController();
  final _slskPort = TextEditingController();
  bool _useToken = true;
  bool _slskEnabled = false;
  String _baseSlskUser = '';
  String _baseSlskPass = '';
  String _baseSlskPort = '';

  String _baseUid = '';
  String _baseToken = '';
  String _baseAppId = '';
  String _baseAppSecret = '';
  String _baseArl = '';

  SettingsDeps get d => widget.deps;

  @override
  void initState() {
    super.initState();
    _loadFromConfig();
    for (final c in _fields) {
      c.addListener(_changed);
    }
  }

  @override
  void dispose() {
    for (final c in _fields) {
      c.dispose();
    }
    super.dispose();
  }

  List<TextEditingController> get _fields => [
    _uid,
    _token,
    _appId,
    _appSecret,
    _arl,
    _slskUser,
    _slskPass,
    _slskPort,
  ];

  void _loadFromConfig() {
    final q = d.config.config.sources.qobuz;
    final dz = d.config.config.sources.deezer;
    final rawQobuz = d.config.raw['qobuz'];
    final hasUseTokenKey =
        rawQobuz is Map && rawQobuz.containsKey('use_auth_token');

    _uid.text = _baseUid = q.emailOrUserid;
    _token.text = _baseToken = q.passwordOrToken;
    _appId.text = _baseAppId = q.appId.isNotEmpty
        ? q.appId
        : kQobuzDefaultAppId;
    _appSecret.text = _baseAppSecret = q.secrets.isNotEmpty
        ? q.secrets.first
        : kQobuzDefaultSecret;
    _useToken = hasUseTokenKey ? q.useAuthToken : true;
    _arl.text = _baseArl = dz.arl;
    final sk = d.config.config.sources.soulseek;
    _slskEnabled = sk.enabled;
    _slskUser.text = _baseSlskUser = sk.username;
    _slskPass.text = _baseSlskPass = sk.password;
    _slskPort.text = _baseSlskPort = sk.listenPort > 0
        ? '${sk.listenPort}'
        : '';
  }

  bool get _soulseekDirty =>
      _slskUser.text != _baseSlskUser ||
      _slskPass.text != _baseSlskPass ||
      _slskPort.text != _baseSlskPort;

  Future<void> _setSoulseek(String key, bool v) async {
    setState(() {
      if (key == 'enabled') _slskEnabled = v;
    });
    await d.config.update({
      'soulseek': {key: v},
    });
  }

  Future<void> _saveSoulseek() async {
    final user = _slskUser.text.trim();
    final portText = _slskPort.text.trim();
    final port = portText.isEmpty ? 0 : int.tryParse(portText);
    if (port == null || (port != 0 && (port < 1024 || port > 65535))) {
      showSettingsSnack(
        context,
        'The port must be a number from 1024 to 65535',
      );
      return;
    }
    final ok = await d.config.update({
      'soulseek': {
        'username': user,
        'password': _slskPass.text,
        'listen_port': port,
      },
    });
    if (!mounted) return;
    if (!ok) {
      showSettingsSnack(context, 'Soulseek save failed');
      return;
    }
    setState(() {
      _baseSlskUser = _slskUser.text;
      _baseSlskPass = _slskPass.text;
      _baseSlskPort = _slskPort.text;
    });
    showSettingsSnack(context, 'Soulseek details updated.');
  }

  void _changed() => setState(() {});

  bool get _qobuzDirty =>
      _uid.text != _baseUid ||
      _token.text != _baseToken ||
      _appId.text != _baseAppId ||
      _appSecret.text != _baseAppSecret;

  bool get _deezerDirty => _arl.text != _baseArl;

  Future<void> _onUseToken(bool v) async {
    setState(() => _useToken = v);
    await d.config.update({
      'qobuz': {'use_auth_token': v},
    });
  }

  Future<void> _saveQobuz() async {
    final uid = _uid.text.trim();
    final token = _token.text.trim();
    if (uid.isEmpty || token.isEmpty) {
      showSettingsSnack(context, 'Qobuz needs both a User ID and a token');
      return;
    }
    final appId = _appId.text.trim().isNotEmpty
        ? _appId.text.trim()
        : kQobuzDefaultAppId;
    final appSecret = _appSecret.text.trim().isNotEmpty
        ? _appSecret.text.trim()
        : kQobuzDefaultSecret;
    final ok = await d.config.update({
      'qobuz': {
        'use_auth_token': _useToken,
        'email_or_userid': uid,
        'password_or_token': token,
        'app_id': appId,
        'secrets': [appSecret],
      },
    });
    if (!mounted) return;
    if (!ok) {
      showSettingsSnack(context, 'Qobuz save failed');
      return;
    }
    setState(() {
      _baseUid = _uid.text;
      _baseToken = _token.text;
      _baseAppId = _appId.text;
      _baseAppSecret = _appSecret.text;
    });
    showSettingsSnack(context, 'Qobuz credentials updated.');
  }

  Future<void> _saveDeezer() async {
    final arl = _arl.text.trim();
    final hadArl = _baseArl.trim().isNotEmpty;
    final ok = await d.config.update({
      'deezer': {'arl': arl},
    });
    if (!mounted) return;
    if (!ok) {
      showSettingsSnack(context, 'Deezer save failed');
      return;
    }
    setState(() => _baseArl = _arl.text);
    if (arl.isNotEmpty) {
      showSettingsSnack(context, 'Deezer credentials updated.');
    } else if (hadArl) {
      showSettingsSnack(context, 'Deezer ARL cleared.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return GroupBody(
      spacing: 26,
      children: [
        SettingsAnchor(
          id: 'account.qobuz',
          child: SettingsSection(
            header: 'Qobuz Account',
            footer:
                'Authentication details used to generate valid Qobuz user '
                'sessions.',
            children: [
              SettingsCustomTile(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ModernTextField(
                      fieldKey: const ValueKey('qobuz_uid'),
                      label: 'Qobuz User ID',
                      controller: _uid,
                      hint: 'e.g. 1234567',
                      help:
                          'Your registered Qobuz email address or numeric '
                          'User ID.',
                    ),
                    const SizedBox(height: 14),
                    ModernTextField(
                      fieldKey: const ValueKey('qobuz_token'),
                      label: 'Auth Token / Password Hash',
                      controller: _token,
                      hint: 'Enter token or MD5 of password',
                      help: 'Pre-hashed MD5 password string or session token.',
                      obscureToggle: true,
                    ),
                  ],
                ),
              ),
              SettingsAnchor(
                id: 'account.token',
                child: SettingsTile.toggle(
                  title: 'Use Session Token Authentication',
                  subtitle:
                      'Bypasses password authentication when a valid token is '
                      'present.',
                  value: _useToken,
                  onChanged: _onUseToken,
                ),
              ),
              SettingsTile.action(
                leading: const SettingsIcon(
                  Icons.key_rounded,
                  color: Tokens.qobuz,
                ),
                title: 'Save Qobuz',
                onTap: _qobuzDirty ? _saveQobuz : null,
              ),
            ],
          ),
        ),
        SettingsAnchor(
          id: 'account.qobuz_keys',
          child: SettingsSection(
            header: 'Qobuz Developer API Keys',
            footer:
                'Qobuz Application ID and Secret required to negotiate API '
                'sessions. Saved with Save Qobuz.',
            children: [
              SettingsCustomTile(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ModernTextField(
                      fieldKey: const ValueKey('qobuz_app_id'),
                      label: 'Qobuz App ID',
                      controller: _appId,
                      hint: 'Default: $kQobuzDefaultAppId',
                      help:
                          'Application Identifier registered with the Qobuz '
                          'developer portal.',
                    ),
                    const SizedBox(height: 14),
                    ModernTextField(
                      fieldKey: const ValueKey('qobuz_app_secret'),
                      label: 'Qobuz App Secret',
                      controller: _appSecret,
                      hint: 'Default: $kQobuzDefaultSecret',
                      help: 'Application Secret key paired with your App ID.',
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        SettingsAnchor(
          id: 'account.deezer',
          child: SettingsSection(
            header: 'Deezer Account',
            footer:
                "FLAC needs a Deezer plan with lossless and 320 kbps MP3 a "
                "paid plan. If your plan can't serve the quality you pick, "
                'downloads drop to the best it can.',
            children: [
              SettingsCustomTile(
                child: ModernTextField(
                  fieldKey: const ValueKey('deezer_arl'),
                  label: 'Deezer ARL Cookie',
                  controller: _arl,
                  hint: 'Long alphanumeric string from your browser cookies',
                  help:
                      'Browser → DevTools → Application → '
                      'Cookies → deezer.com → copy the \'arl\' value.',
                  obscureToggle: true,
                ),
              ),
              SettingsTile.action(
                leading: const SettingsIcon(
                  Icons.key_rounded,
                  color: Tokens.deezer,
                ),
                title: 'Save Deezer',
                onTap: _deezerDirty ? _saveDeezer : null,
              ),
            ],
          ),
        ),
        SettingsAnchor(
          id: 'account.soulseek',
          child: SettingsSection(
            header: 'Soulseek',
            footer:
                'Mai-An only connects to Soulseek through a VPN, and only '
                'while it can show you that it is connected. If the VPN '
                'drops, it disconnects at once. Leaving Mai-An disconnects '
                'as soon as the files that are moving finish. Soulseek sends '
                'your password unencrypted, so use one you use nowhere else.',
            children: [
              SettingsTile.toggle(
                title: 'Soulseek in Search',
                subtitle: 'Adds Soulseek to the source switch.',
                value: _slskEnabled,
                onChanged: (v) => _setSoulseek('enabled', v),
              ),
              SettingsCustomTile(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ModernTextField(
                      fieldKey: const ValueKey('soulseek_user'),
                      label: 'Soulseek username',
                      controller: _slskUser,
                      hint: 'Your own account name',
                      help:
                          'Use the account you already have. Soulseek bans '
                          'made-up or random names.',
                    ),
                    const SizedBox(height: 14),
                    ModernTextField(
                      fieldKey: const ValueKey('soulseek_pass'),
                      label: 'Password',
                      controller: _slskPass,
                      hint: 'Soulseek password',
                      obscureToggle: true,
                    ),
                    const SizedBox(height: 14),
                    ModernTextField(
                      fieldKey: const ValueKey('soulseek_port'),
                      label: 'Forwarded port',
                      controller: _slskPort,
                      hint: 'e.g. 51234',
                      help:
                          'The port your VPN forwards to this phone. Other '
                          'users connect to you on it.',
                    ),
                  ],
                ),
              ),
              SettingsTile.action(
                leading: const SettingsIcon(
                  Icons.key_rounded,
                  color: Color(0xFFFFD60A),
                ),
                title: 'Save Soulseek',
                onTap: _soulseekDirty ? _saveSoulseek : null,
              ),
            ],
          ),
        ),
      ],
    );
  }
}
