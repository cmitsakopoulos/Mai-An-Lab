import 'dart:convert';

import 'package:mai_an_core/formats.dart';
import 'package:mai_an_core/shared_settings.dart'
    show kAccentChoices, kDeviceIcons;

import 'ui/across.dart';
import 'ui/app.dart';
import 'ui/components.dart';
import 'ui/core.dart';
import 'ui/download_jobs.dart';
import 'ui/drives.dart';
import 'ui/edit.dart';
import 'ui/format_card.dart';
import 'ui/mac_player.dart';
import 'ui/morph.dart';
import 'ui/net_graph.dart';
import 'ui/omni.dart';
import 'ui/suggest.dart';
import 'ui/look.dart';
import 'ui/lyrics.dart';
import 'ui/road.dart';
import 'ui/covers.dart';
import 'ui/page_assistant.dart';
import 'ui/page_audio.dart';
import 'ui/page_devices.dart';
import 'ui/page_downloads.dart';
import 'ui/page_home.dart';
import 'ui/page_welcome.dart';
import 'ui/health_card.dart';
import 'ui/page_library.dart';
import 'ui/page_library_files.dart';
import 'ui/page_backup.dart';
import 'ui/page_mcp.dart';
import 'ui/page_household.dart';
import 'ui/page_friends.dart';
import 'ui/page_music_apps.dart';
import 'ui/page_page_access.dart';
import 'ui/page_party.dart';
import 'ui/page_listening.dart';
import 'ui/page_metadata.dart';
import 'ui/page_phone.dart';
import 'ui/page_playlists.dart';
import 'ui/page_search.dart';
import 'ui/soulseek_session.dart';
import 'ui/home_search.dart';
import 'ui/page_settings.dart';
import 'ui/page_together.dart';
import 'ui/send_songs.dart';
import 'ui/page_updates.dart';
import 'ui/pcm_audio.dart';
import 'ui/player.dart';
import 'ui/punch_worklet.dart';
import 'ui/sound_graph.dart';
import 'ui/rpc.dart';
import 'ui/select.dart';
import 'ui/slide.dart';
import 'ui/song_sheet.dart';
import 'ui/state.dart';

/// The accent colours, as the phone offers them.
final _accentsJs =
    '/// [name, colour] of each accent offered.\n'
    'export const ACCENTS = ${jsonEncode([
      for (final (name, hex) in kAccentChoices) [name, hex],
    ])};\n';

/// The icons a device can have.
final _deviceIconsJs =
    'export const DEVICE_ICONS = ${jsonEncode([
      for (final (name, label) in kDeviceIcons) [name, label],
    ])};\n';

/// The qualities a file can be kept or streamed in, for the format card.
final _formatsJs =
    'export const FORMATS = ${jsonEncode([
      for (final f in FormatProfile.deviceFormats) {'wire': f.wire, 'family': f.family.name, 'type': f.family.label, 'label': f.transferLabel, 'says': f.transcodes ? f.subtitle : 'The same file, unchanged', if (f.isLossy) 'kbps': f.bitrateKbps},
    ])};\n'
    "export const DEFAULT_FORMAT = '${FormatProfile.suggested().wire}';\n";

/// Native ES modules for the Mac Companion control page (no JS build step).
/// Served by `UiServer` under `/js/...` with `text/javascript; charset=utf-8`.
final Map<String, String> uiModules = Map.unmodifiable({
  '/js/app.js': uiAppJs,
  '/js/accents.js': _accentsJs,
  '/js/device_icons.js': _deviceIconsJs,
  '/js/across.js': uiAcrossJs,
  '/js/formats.js': _formatsJs,
  '/js/format_card.js': uiFormatCardJs,
  '/js/slide.js': uiSlideJs,
  '/js/select.js': uiSelectJs,
  '/js/state.js': uiStateJs,
  '/js/look.js': uiLookJs,
  '/js/rpc.js': uiRpcJs,
  '/js/core.js': uiCoreJs,
  '/js/download_jobs.js': uiDownloadJobsJs,
  '/js/components.js': uiComponentsJs,
  '/js/covers.js': uiCoversJs,
  '/js/edit.js': uiEditJs,
  '/js/library_files.js': uiLibraryFilesJs,
  '/js/mcp.js': uiMcpJs,
  '/js/page_access.js': uiPageAccessJs,
  '/js/music_apps.js': uiMusicAppsJs,
  '/js/household.js': uiHouseholdJs,
  '/js/drives.js': uiDrivesJs,
  '/js/health.js': uiHealthJs,
  '/js/friends.js': uiFriendsJs,
  '/js/party.js': uiPartyJs,
  '/js/morph.js': uiMorphJs,
  '/js/netgraph.js': uiNetGraphJs,
  '/js/backup.js': uiBackupJs,
  '/js/player.js': uiPlayerJs,
  '/js/omni.js': uiOmniJs,
  '/js/suggest.js': uiSuggestJs,
  '/js/lyrics.js': uiLyricsJs,
  '/js/road.js': uiRoadJs,
  '/js/macplayer.js': uiMacPlayerJs,
  '/js/pcmaudio.js': uiPcmAudioJs,
  '/js/song.js': uiSongSheetJs,
  '/js/punch-worklet.js': uiPunchWorkletJs,
  '/js/sound.js': uiSoundGraphJs,
  '/js/pages/home.js': uiPageHomeJs,
  '/js/pages/welcome.js': uiPageWelcomeJs,
  '/js/pages/devices.js': uiPageDevicesJs,
  '/js/pages/phone.js': uiPagePhoneJs,
  '/js/pages/library.js': uiPageLibraryJs,
  '/js/pages/metadata.js': uiPageMetadataJs,
  '/js/pages/listening.js': uiPageListeningJs,
  '/js/pages/playlists.js': uiPagePlaylistsJs,
  '/js/pages/assistant.js': uiPageAssistantJs,
  '/js/pages/search.js': uiPageSearchJs,
  '/js/pages/home_search.js': uiHomeSearchJs,
  '/js/soulseek.js': uiSoulseekJs,
  '/js/pages/downloads.js': uiPageDownloadsJs,
  '/js/pages/audio.js': uiPageAudioJs,
  '/js/send.js': uiSendSongsJs,
  '/js/pages/updates.js': uiPageUpdatesJs,
  '/js/pages/settings.js': uiPageSettingsJs,
  '/js/pages/together.js': uiPageTogetherJs,
});

/// Backwards-compatible shim for any caller requesting `/app.js`.
const uiJs = "import '/js/app.js';\n";
