import 'dart:io';

import 'package:flutter/material.dart';

import '../scan/library_folder.dart' show storagePathsFor;
import '../sources/source_config.dart';
import '../ui/tokens.dart';
import 'folder_browser.dart';
import 'settings_kit.dart';
import 'settings_page.dart';
import '../soulseek/soulseek_ui.dart';
import '../soulseek/soulseek_session.dart';
import '../soulseek/iphone_soulseek_transfer.dart';
import '../soulseek/iphone_sharing.dart';
import '../soulseek/iphone_sharing_page.dart';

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
  final _slskVersion = TextEditingController();
  bool _useToken = true;
  bool _slskEnabled = false;
  String _baseSlskUser = '';
  String _baseSlskPass = '';
  String _baseSlskPort = '';
  String _baseSlskVersion = '';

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
    _slskVersion,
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
    _slskVersion.text = _baseSlskVersion = '${sk.clientVersion}';
  }

  bool get _soulseekDirty =>
      _slskUser.text != _baseSlskUser ||
      _slskPass.text != _baseSlskPass ||
      _slskPort.text != _baseSlskPort ||
      _slskVersion.text != _baseSlskVersion;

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
      notifySettings('The port must be a number from 1024 to 65535');
      return;
    }
    final versionText = _slskVersion.text.trim();
    final version = versionText.isEmpty
        ? kSoulseekDefaultClientVersion
        : int.tryParse(versionText);
    final versionWhy = version == null
        ? 'The client version must be a number'
        : soulseekClientVersionProblem(version);
    if (versionWhy != null) {
      notifySettings(versionWhy);
      return;
    }
    final ok = await d.config.update({
      'soulseek': {
        'username': user,
        'password': _slskPass.text,
        'listen_port': port,
        'client_version': version,
      },
    });
    if (!mounted) return;
    if (!ok) {
      notifySettings('Soulseek save failed');
      return;
    }
    setState(() {
      _baseSlskUser = _slskUser.text;
      _baseSlskPass = _slskPass.text;
      _baseSlskPort = _slskPort.text;
      _slskVersion.text = _baseSlskVersion = '$version';
    });
    notifySettings('Soulseek details updated.');
  }

  void _changed() => setState(() {});

  // ── Soulseek sharing (M3) ───────────────────────────────────────────

  SoulseekConfig get _sk => d.config.config.sources.soulseek;

  Future<void> _pickShareFolder() async {
    final sp = await storagePathsFor(d.dataDir);
    if (!mounted) return;
    final path = await showFolderBrowser(
      context,
      label: 'Shared Folder',
      isPrivate: sp.isAppPrivate,
      documentsDir: d.soulseekShares?.iphoneFolder?.documents.path,
    );
    if (path == null || !mounted) return;
    if (d.soulseekShares?.iphoneFolder != null) {
      await _setPhoneShare(path);
      return;
    }
    final ok = await d.config.update({
      'soulseek': {'share_folder': path},
    });
    if (!mounted) return;
    if (!ok) {
      notifySettings('Soulseek save failed');
      return;
    }
    setState(() {});
    await _rescanShares();
  }

  Future<void> _setPhoneShare(String? path) async {
    final selection = d.soulseekShares!.iphoneFolder!;
    if ((path ?? '') == selection.path) return;
    try {
      if (path == null) {
        await selection.clear();
      } else {
        await selection.select(path);
      }
      if (d.iphoneSoulseek case final session?
          when session.iphoneMode == IPhoneSoulseekMode.direct) {
        await session.goOffline(OfflineReason.user);
      }
      if (!mounted) return;
      setState(() {});
      await _rescanShares();
    } on FileSystemException catch (e) {
      if (mounted) notifySettings(e.message);
    }
  }

  Future<void> _rescanShares() async {
    final shares = d.soulseekShares;
    if (shares == null) return;
    final root = shares.folder();
    // The suggested folder is made for the user, ready to fill.
    if (shares.iphoneFolder == null && _sk.shareFolder.isEmpty) {
      try {
        await Directory(root).create(recursive: true);
      } on FileSystemException catch (e) {
        debugPrint('Soulseek share folder: $e');
      }
    }
    final list = await shares.rescan();
    if (!mounted) return;
    notifySettings(
      root.isEmpty
          ? 'Folder sharing is off.'
          : list.isEmpty
          ? 'Nothing to share yet: add music to ${_lastPart(root)}.'
          : shares.iphoneFolder != null
          ? '${list.length} audio file${list.length == 1 ? '' : 's'} ready for the next direct session.'
          : 'Sharing ${list.length} file${list.length == 1 ? '' : 's'}.',
    );
  }

  Future<void> _setSlots(String key, int n) async {
    await d.config.update({
      'soulseek': {key: n},
    });
    if (mounted) setState(() {});
  }

  static String _lastPart(String path) =>
      path.substring(path.lastIndexOf('/') + 1);

  Future<String?> _pickPhoneFolder(BuildContext context) async {
    final sp = await storagePathsFor(d.dataDir);
    if (!context.mounted) return null;
    return showFolderBrowser(
      context,
      label: 'Shared Folder',
      isPrivate: sp.isAppPrivate,
      documentsDir: d.iphoneSharing?.documents.path,
    );
  }

  // One entry into Sharing, so Settings and the Soulseek sheet show the
  // same state and offer the same controls.
  Widget _phoneSharingSection(IPhoneSharing sharing) {
    final sk = _sk;
    const slots = [1, 2, 3, 4, 5, 6, 8, 10];
    return SettingsAnchor(
      id: 'account.soulseek_sharing',
      child: SettingsSection(
        header: 'Sharing on this iPhone',
        footer:
            'Choose what peers can see, follow uploads and stop sharing. '
            'The Mac chooses its own share.',
        children: [
          ListenableBuilder(
            listenable: Listenable.merge([
              sharing,
              ?sharing.session?.listenable,
            ]),
            builder: (context, _) => SettingsTile.nav(
              leading: SettingsIcon(
                Icons.ios_share_rounded,
                color: context.decor(const Color(0xFFFFD60A)),
              ),
              title: 'Sharing',
              subtitle: sharingSummary(sharing),
              onTap: () => showIPhoneSharing(
                context,
                sharing,
                pickFolder: _pickPhoneFolder,
              ),
            ),
          ),
          SettingsPickerTile<int>(
            title: 'Uploads at once',
            value: sk.uploadSlotsWifi < sk.uploadSlotsCellular
                ? sk.uploadSlotsWifi
                : sk.uploadSlotsCellular,
            options: [for (final n in slots) SettingsOption(n, '$n')],
            onChanged: (n) async {
              await d.config.update({
                'soulseek': {
                  'upload_slots_wifi': n,
                  'upload_slots_cellular': n,
                },
              });
              if (mounted) setState(() {});
            },
          ),
        ],
      ),
    );
  }

  Widget _sharingSection() {
    if (d.iphoneSharing case final sharing?) {
      sharing.pickFolder ??= _pickPhoneFolder;
      return _phoneSharingSection(sharing);
    }
    final shares = d.soulseekShares!;
    final sk = _sk;
    final root = shares.folder();
    const slots = [1, 2, 3, 4, 5, 6, 8, 10];
    return SettingsAnchor(
      id: 'account.soulseek_sharing',
      child: SettingsSection(
        header: Platform.isIOS ? 'Sharing on this iPhone' : 'Soulseek sharing',
        footer: Platform.isIOS
            ? 'The direct route shares audio from this folder. Changing folders ends the direct session. The Mac chooses its own share.'
            : 'Everything in this folder is shared while you are online.',
        info:
            'Soulseek asks everyone to share. While you are online, other '
            'users can search and download the music in this folder, and '
            'only this folder. Put in it only music you are allowed to '
            'share. Uploads stop when you go offline.',
        children: [
          SettingsTile.nav(
            leading: SettingsIcon(
              Icons.folder_shared_rounded,
              color: context.decor(const Color(0xFFFFD60A)),
            ),
            title: 'Shared folder',
            subtitle: root.isEmpty ? 'No shared folder' : root,
            onTap: Platform.isAndroid || shares.iphoneFolder != null
                ? _pickShareFolder
                : null,
          ),
          if (shares.iphoneFolder != null && root.isNotEmpty)
            SettingsTile.action(
              title: 'Stop sharing this folder',
              onTap: () => _setPhoneShare(null),
            ),
          ListenableBuilder(
            listenable: shares,
            builder: (context, _) => SettingsTile.action(
              title: shares.scanning ? 'Reading the folder…' : 'Rescan',
              subtitle: shares.entries == null
                  ? 'Read when you next go online.'
                  : '${shares.fileCount} file${shares.fileCount == 1 ? '' : 's'} ${shares.iphoneFolder == null ? 'shared' : 'found'}',
              onTap: shares.scanning ? null : _rescanShares,
            ),
          ),
          if (shares.iphoneFolder != null)
            SettingsPickerTile<int>(
              title: 'Uploads at once',
              value: sk.uploadSlotsWifi < sk.uploadSlotsCellular
                  ? sk.uploadSlotsWifi
                  : sk.uploadSlotsCellular,
              options: [for (final n in slots) SettingsOption(n, '$n')],
              onChanged: (n) async {
                await d.config.update({
                  'soulseek': {
                    'upload_slots_wifi': n,
                    'upload_slots_cellular': n,
                  },
                });
                if (mounted) setState(() {});
              },
            )
          else ...[
            SettingsPickerTile<int>(
              title: 'Uploads at once on Wi-Fi',
              value: sk.uploadSlotsWifi,
              options: [for (final n in slots) SettingsOption(n, '$n')],
              onChanged: (n) => _setSlots('upload_slots_wifi', n),
            ),
            SettingsPickerTile<int>(
              title: 'Uploads at once on mobile data',
              info: 'No speed limit: fewer at once each finish sooner.',
              value: sk.uploadSlotsCellular,
              options: [for (final n in slots) SettingsOption(n, '$n')],
              onChanged: (n) => _setSlots('upload_slots_cellular', n),
            ),
          ],
        ],
      ),
    );
  }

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
      notifySettings('Qobuz needs both a User ID and a token');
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
      notifySettings('Qobuz save failed');
      return;
    }
    setState(() {
      _baseUid = _uid.text;
      _baseToken = _token.text;
      _baseAppId = _appId.text;
      _baseAppSecret = _appSecret.text;
    });
    notifySettings('Qobuz credentials updated.');
  }

  Future<void> _saveDeezer() async {
    final arl = _arl.text.trim();
    final hadArl = _baseArl.trim().isNotEmpty;
    final ok = await d.config.update({
      'deezer': {'arl': arl},
    });
    if (!mounted) return;
    if (!ok) {
      notifySettings('Deezer save failed');
      return;
    }
    setState(() => _baseArl = _arl.text);
    if (arl.isNotEmpty) {
      notifySettings('Deezer credentials updated.');
    } else if (hadArl) {
      notifySettings('Deezer ARL cleared.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return GroupBody(
      spacing: 26,
      children: [
        if (Platform.isIOS)
          const Text(
            'Qobuz and Deezer account searches, previews and downloads are unavailable here. This iPhone cannot verify a protected connection to these services. Saved credentials are kept.',
          ),
        SettingsAnchor(
          id: 'account.qobuz',
          child: SettingsSection(
            header: 'Qobuz Account',
            info:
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
                      info:
                          'Your registered Qobuz email address or numeric '
                          'User ID.',
                    ),
                    const SizedBox(height: 14),
                    ModernTextField(
                      fieldKey: const ValueKey('qobuz_token'),
                      label: 'Auth Token / Password Hash',
                      controller: _token,
                      hint: 'Enter token or MD5 of password',
                      info: 'Pre-hashed MD5 password string or session token.',
                      obscureToggle: true,
                    ),
                  ],
                ),
              ),
              SettingsAnchor(
                id: 'account.token',
                child: SettingsTile.toggle(
                  title: 'Use Session Token Authentication',
                  info:
                      'Bypasses password authentication when a valid token is '
                      'present.',
                  value: _useToken,
                  onChanged: _onUseToken,
                ),
              ),
              SettingsTile.action(
                leading: SettingsIcon(
                  Icons.key_rounded,
                  color: context.decor(Tokens.qobuz),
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
            footer: 'Saved with Save Qobuz.',
            info:
                'Qobuz Application ID and Secret required to negotiate API '
                'sessions.',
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
                      info:
                          'Application Identifier registered with the Qobuz '
                          'developer portal.',
                    ),
                    const SizedBox(height: 14),
                    ModernTextField(
                      fieldKey: const ValueKey('qobuz_app_secret'),
                      label: 'Qobuz App Secret',
                      controller: _appSecret,
                      hint: 'Default: $kQobuzDefaultSecret',
                      info: 'Application Secret key paired with your App ID.',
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
            info:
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
                  info:
                      'Browser → DevTools → Application → '
                      'Cookies → deezer.com → copy the \'arl\' value.',
                  obscureToggle: true,
                ),
              ),
              SettingsTile.action(
                leading: SettingsIcon(
                  Icons.key_rounded,
                  color: context.decor(Tokens.deezer),
                ),
                title: 'Save Deezer',
                onTap: _deezerDirty ? _saveDeezer : null,
              ),
            ],
          ),
        ),
        if (d.iphoneSoulseek case final session?)
          SettingsSection(
            header: 'Soulseek connection',
            children: [
              SettingsCustomTile(
                child: IPhoneSoulseekChoices(session: session),
              ),
              SettingsAnchor(
                id: 'account.soulseek_download_confirmation',
                child: ListenableBuilder(
                  listenable: session.listenable,
                  builder: (context, _) => SettingsTile.toggle(
                    title: 'Ask before downloading',
                    value: session.askBeforeDownloading,
                    onChanged: (ask) =>
                        setAskBeforeSoulseekDownload(context, session, ask),
                  ),
                ),
              ),
              SettingsTile.action(
                title: 'Open Soulseek session',
                onTap: () => showSoulseekSheet(context, session),
              ),
            ],
          ),
        if (!Platform.isIOS)
          SettingsAnchor(
            id: 'account.soulseek',
            child: SettingsSection(
              header: 'Soulseek',
              footer:
                  'Soulseek sends your password unencrypted: use one you use '
                  'nowhere else.',
              info: Platform.isIOS
                  ? 'Choose a connection in Search → Soulseek. On this iPhone uses normal routing. Peers may see your IP address.'
                  : 'Mai-An only connects to Soulseek through a VPN, and only '
                        'while it can show you that it is connected. If the VPN '
                        'drops, it disconnects at once. Leaving Mai-An disconnects '
                        'as soon as the files that are moving finish.\n\n'
                        'Soulseek sends your password unencrypted, so use one you use '
                        'nowhere else.',
              children: [
                if (!Platform.isIOS)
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
                        info:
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
                        label: Platform.isIOS
                            ? 'Listening port'
                            : 'Forwarded port',
                        controller: _slskPort,
                        hint: 'e.g. 51234',
                        info: Platform.isIOS
                            ? 'The port peers use to connect to this iPhone.'
                            : 'The port your VPN forwards to this phone. Other '
                                  'users connect to you on it.',
                      ),
                      const SizedBox(height: 14),
                      ModernTextField(
                        fieldKey: const ValueKey('soulseek_client_version'),
                        label: 'Client version',
                        controller: _slskVersion,
                        hint: '$kSoulseekDefaultClientVersion',
                        info:
                            'The number Mai-An identifies itself with on '
                            'Soulseek. It must not be another client\'s; '
                            'change it only if someone reports a clash. '
                            'Leave empty for the default.',
                      ),
                    ],
                  ),
                ),
                SettingsTile.action(
                  leading: SettingsIcon(
                    Icons.key_rounded,
                    color: context.decor(const Color(0xFFFFD60A)),
                  ),
                  title: 'Save Soulseek',
                  onTap: _soulseekDirty ? _saveSoulseek : null,
                ),
              ],
            ),
          ),
        if ((_slskEnabled || Platform.isIOS) && d.soulseekShares != null)
          _sharingSection(),
      ],
    );
  }
}
