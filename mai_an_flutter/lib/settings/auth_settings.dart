import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../scan/library_folder.dart' show storagePathsFor;
import 'package:mai_an_core/shared_settings.dart' show SharedSetting;
import '../sources/source_config.dart';
import '../ui/tokens.dart';
import 'folder_browser.dart';
import '../soulseek/iphone_sharing.dart';
import '../soulseek/iphone_sharing_page.dart';
import 'groups.dart' show kDefaultQualityOptions;
import 'settings_kit.dart';
import 'settings_page.dart';
import '../soulseek/engine_setup.dart';
import '../soulseek/soulseek_ui.dart';
import '../soulseek/soulseek_session.dart';
import '../soulseek/iphone_soulseek_transfer.dart';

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
  final _slskUser = TextEditingController();
  final _slskPass = TextEditingController();
  final _slskPort = TextEditingController();
  final _slskVersion = TextEditingController();
  bool _slskEnabled = false;
  String _quality = '';
  String _baseSlskUser = '';
  String _baseSlskPass = '';
  String _baseSlskPort = '';
  String _baseSlskVersion = '';

  SettingsDeps get d => widget.deps;

  @override
  void initState() {
    super.initState();
    _loadFromConfig();
    for (final c in _fields) {
      c.addListener(_changed);
    }
    d.config.addListener(_qualityElsewhere);
  }

  /// The default quality is shared: another device may have changed it.
  void _qualityElsewhere() {
    final q = d.config.string('general', 'default_quality', '').toLowerCase();
    if (mounted && q != _quality) setState(() => _quality = q);
  }

  @override
  void dispose() {
    d.config.removeListener(_qualityElsewhere);
    for (final c in _fields) {
      c.dispose();
    }
    super.dispose();
  }

  List<TextEditingController> get _fields => [
    _slskUser,
    _slskPass,
    _slskPort,
    _slskVersion,
  ];

  void _loadFromConfig() {
    final sk = d.config.config.sources.soulseek;
    _slskEnabled = sk.enabled;
    _quality = d.config.string('general', 'default_quality', '').toLowerCase();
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

  Future<void> _setQuality(String q) async {
    setState(() => _quality = q);
    d.shared?.changing(SharedSetting.defaultQuality);
    await d.config.update({
      'general': {'default_quality': q},
    });
  }

  /// Which device downloads and at what quality: moved here from Storage,
  /// which keeps folders only (5.3 fixes W3).
  Widget _downloadsSection() {
    final household = d.sync?.householdDownloads;
    Widget quality() => SettingsAnchor(
      id: 'account.quality',
      child: SettingsPickerTile<String>(
        leading: const SettingsIcon(Icons.high_quality_rounded),
        title: 'Default quality',
        value: _quality,
        options: kDefaultQualityOptions,
        across: (key: SharedSetting.defaultQuality.key, wire: (q) => q),
        onChanged: _setQuality,
      ),
    );
    Widget section(List<Widget> rows) => SettingsSection(
      header: 'Downloads',
      info:
          'Pick a tier to skip the quality sheet on every download. '
          '"Ask every time" restores the prompt. The same on all your '
          'devices.',
      children: rows,
    );
    if (household == null) return section([quality()]);
    return ListenableBuilder(
      listenable: household,
      builder: (context, _) {
        final devices = [
          for (final dev in household.devices)
            if (dev.sources.contains('soulseek')) dev,
        ];
        // One row, shown once another device can download too. On iPhone,
        // Soulseek downloads never delegate via the household default, so
        // offering the switch here has no effect on this phone and would only
        // change Android devices in the household.
        final showDownloadOn =
            defaultTargetPlatform != TargetPlatform.iOS &&
            devices.any((dev) => dev.uid.isNotEmpty);
        return section([
          if (showDownloadOn)
            SettingsAnchor(
              id: 'account.download_device',
              child: SettingsPickerTile<String>(
                leading: const SettingsIcon(Icons.devices_rounded),
                title: 'Download on',
                value: household.targetFor('soulseek'),
                options: [
                  for (final dev in devices) SettingsOption(dev.uid, dev.name),
                ],
                onChanged: (uid) => household.setDefault('soulseek', uid),
              ),
            ),
          quality(),
        ]);
      },
    );
  }

  // ── Soulseek sharing (M3) ───────────────────────────────────────────

  SoulseekConfig get _sk => d.config.config.sources.soulseek;

  Future<void> _pickShareFolder() async {
    final sp = await storagePathsFor(d.dataDir);
    if (!mounted) return;
    final path = await showFolderBrowser(
      context,
      label: 'Shared folder',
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
    return SettingsSection(
      header: 'Sharing on this iPhone',
      footer:
          'Choose what peers can see, follow uploads and stop sharing. '
          'The Mac chooses its own share.',
      children: [
        ListenableBuilder(
          listenable: Listenable.merge([sharing, ?sharing.session?.listenable]),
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
              'soulseek': {'upload_slots_wifi': n, 'upload_slots_cellular': n},
            });
            if (mounted) setState(() {});
          },
        ),
      ],
    );
  }

  Widget _sharingSection() {
    Widget anchored(Widget child) =>
        SettingsAnchor(id: 'account.soulseek_sharing', child: child);

    final sharing = d.iphoneSharing;
    if (sharing != null) {
      sharing.pickFolder ??= _pickPhoneFolder;
      return anchored(_phoneSharingSection(sharing));
    }
    final shares = d.soulseekShares!;
    final sk = _sk;
    final root = shares.folder();
    const slots = [1, 2, 3, 4, 5, 6, 8, 10];
    return anchored(
      SettingsSection(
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

  @override
  Widget build(BuildContext context) {
    return GroupBody(
      spacing: 26,
      children: [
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
                // Install from here too (PLAN_ONBOARDING O6).
                if (d.sync?.updateChecker case final u? when u.engine != null)
                  SettingsCustomTile(
                    child: EngineSetupCard(
                      setup: EngineSetup(u),
                      explain: false,
                    ),
                  ),
                if (!Platform.isIOS)
                  SettingsTile.toggle(
                    title: 'Use Soulseek',
                    subtitle: 'Search and download from Soulseek',
                    value: _slskEnabled,
                    onChanged: (v) => _setSoulseek('enabled', v),
                  ),
                SettingsCustomTile(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ModernTextField(
                        fieldKey: const ValueKey('soulseek_user'),
                        label: 'Username',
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
                    ],
                  ),
                ),
                // Rarely touched (5.3 fixes W8).
                SettingsDisclosure(
                  children: [
                    SettingsCustomTile(
                      child: ModernTextField(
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
                    ),
                  ],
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
        _downloadsSection(),
        if ((_slskEnabled || Platform.isIOS) && d.soulseekShares != null)
          _sharingSection(),
      ],
    );
  }
}
