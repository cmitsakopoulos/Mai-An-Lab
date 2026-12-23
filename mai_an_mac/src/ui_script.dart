import 'ui/app.dart';
import 'ui/components.dart';
import 'ui/core.dart';
import 'ui/download_jobs.dart';
import 'ui/mac_player.dart';
import 'ui/morph.dart';
import 'ui/net_graph.dart';
import 'ui/omni.dart';
import 'ui/suggest.dart';
import 'ui/lyrics.dart';
import 'ui/road.dart';
import 'ui/covers.dart';
import 'ui/page_assistant.dart';
import 'ui/page_audio.dart';
import 'ui/page_devices.dart';
import 'ui/page_downloads.dart';
import 'ui/page_home.dart';
import 'ui/page_welcome.dart';
import 'ui/page_library.dart';
import 'ui/page_library_files.dart';
import 'ui/page_backup.dart';
import 'ui/page_mcp.dart';
import 'ui/page_household.dart';
import 'ui/page_friends.dart';
import 'ui/page_page_access.dart';
import 'ui/page_party.dart';
import 'ui/page_listening.dart';
import 'ui/page_metadata.dart';
import 'ui/page_phone.dart';
import 'ui/page_playlists.dart';
import 'ui/page_search.dart';
import 'ui/page_settings.dart';
import 'ui/page_together.dart';
import 'ui/page_transfers.dart';
import 'ui/page_updates.dart';
import 'ui/player.dart';
import 'ui/punch_worklet.dart';
import 'ui/rpc.dart';
import 'ui/song_sheet.dart';
import 'ui/state.dart';

/// Native ES modules for the Mac Companion control page (no JS build step).
/// Served by `UiServer` under `/js/...` with `text/javascript; charset=utf-8`.
final Map<String, String> uiModules = Map.unmodifiable({
  '/js/app.js': uiAppJs,
  '/js/state.js': uiStateJs,
  '/js/rpc.js': uiRpcJs,
  '/js/core.js': uiCoreJs,
  '/js/download_jobs.js': uiDownloadJobsJs,
  '/js/components.js': uiComponentsJs,
  '/js/covers.js': uiCoversJs,
  '/js/library_files.js': uiLibraryFilesJs,
  '/js/mcp.js': uiMcpJs,
  '/js/page_access.js': uiPageAccessJs,
  '/js/household.js': uiHouseholdJs,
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
  '/js/song.js': uiSongSheetJs,
  '/js/punch-worklet.js': uiPunchWorkletJs,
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
  '/js/pages/downloads.js': uiPageDownloadsJs,
  '/js/pages/audio.js': uiPageAudioJs,
  '/js/pages/transfers.js': uiPageTransfersJs,
  '/js/pages/updates.js': uiPageUpdatesJs,
  '/js/pages/settings.js': uiPageSettingsJs,
  '/js/pages/together.js': uiPageTogetherJs,
});

/// Backwards-compatible shim for any caller requesting `/app.js`.
const uiJs = "import '/js/app.js';\n";
