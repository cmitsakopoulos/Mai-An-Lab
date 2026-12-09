/// Canonical confirmation dialog texts shared between the phone and the Mac
/// Companion over RPC (`ui.confirms`), so destructive or consequential actions
/// say the exact same thing on both devices.
///
/// Placeholders like `{name}`, `{count}`, `{device}`, `{seed}` and `{size}` are
/// interpolated by the caller when present.
const Map<String, Map<String, Object?>> kRemoteConfirms = {
  'queue.clear_upcoming': {
    'title': 'Clear up next?',
    'message': 'Clear the {count} tracks after this one on {device}?',
    'confirm': 'Clear',
    'cancel': 'Cancel',
    'danger': true,
  },
  'playlist.delete': {
    'title': 'Delete playlist?',
    'message':
        'Delete "{name}" from the phone? The tracks stay in the library.',
    'confirm': 'Delete',
    'cancel': 'Cancel',
    'danger': true,
  },
  'playlist.rebuild_walk': {
    'title': 'Rebuild walk playlist?',
    'message':
        'Walk again from {seed}? Songs you added, removed or moved are replaced.',
    'confirm': 'Rebuild',
    'cancel': 'Cancel',
    'danger': false,
  },
  'playlist.resize_walk': {
    'title': 'Resize walk playlist?',
    'message': 'Rebuild the walk at {size} songs? Your edits to it go.',
    'confirm': 'Rebuild',
    'cancel': 'Cancel',
    'danger': false,
  },
  'library.remove_missing': {
    'title': 'Remove missing files?',
    'message':
        'Removes library entries whose audio files no longer exist on the phone.',
    'confirm': 'Remove',
    'cancel': 'Cancel',
    'danger': true,
  },
  'library.rescan': {
    'title': 'Rescan library?',
    'message':
        'Scans your music folders on the phone for new, changed or moved tracks.',
    'confirm': 'Rescan',
    'cancel': 'Cancel',
    'danger': false,
  },
  'settings.clear_secret': {
    'title': 'Clear saved credential?',
    'message': 'Removes "{name}" from the phone.',
    'confirm': 'Clear',
    'cancel': 'Cancel',
    'danger': true,
  },
  'metadata.apply_batch': {
    'title': 'Write metadata to audio files?',
    'message':
        'Writes edits for {count} tracks to the audio files on the phone and updates the library.',
    'confirm': 'Apply',
    'cancel': 'Cancel',
    'danger': false,
  },
  'soulseek.connect': {
    'title': 'Go online on Soulseek?',
    'message':
        'Connects your phone to the Soulseek network. The phone enforces the VPN check and keeps its foreground notification visible.',
    'confirm': 'Go online',
    'cancel': 'Cancel',
    'danger': false,
  },
  'dsp.delete_preset': {
    'title': "Delete '{name}'?",
    'message': 'This custom EQ preset will be removed.',
    'confirm': 'Delete',
    'cancel': 'Cancel',
    'danger': true,
  },
  'library.rebuild_analysis': {
    'title': 'Rebuild Acoustic Index?',
    'message':
        'Purges existing DSP features and recomputes {count} tracks on the phone from scratch. Your audio files and play counts will NOT be touched.',
    'confirm': 'Rebuild All',
    'cancel': 'Cancel',
    'danger': true,
  },
  'library.delete_duplicates': {
    'title': 'Delete {count} duplicate files?',
    'message':
        'Permanently deletes the selected duplicate audio files from the phone and removes them from the library.',
    'confirm': 'Delete',
    'cancel': 'Cancel',
    'danger': true,
  },
  'library.delete_tracks': {
    'title': 'Delete {count} track(s) from phone?',
    'message':
        'Deletes the selected file(s) from the phone where another device holds the very same file; the rest stay. The songs stay in your library, greyed out on the phone.',
    'confirm': 'Delete',
    'cancel': 'Cancel',
    'danger': true,
  },
  // Settings → Database Management: the phone's dialogs read these too.
  'maintenance.library_index': {
    'title': 'Clear Library Index?',
    'message':
        'This will clear the index of the music files on this phone and delete every playlist, leaving configuration, history, and play counts intact.\n\nYour library is shared, so the playlists are deleted on every linked device too. The songs stay, and a scan finds the files again. Your actual music files will NOT be touched.',
    'confirm': 'Clear Index',
    'cancel': 'Cancel',
    'danger': true,
  },
  'maintenance.dsp_features': {
    'title': 'Clear DSP Features?',
    'message':
        'This will purge all extracted acoustic DSP features and PCA space definitions, forcing a full recalculation/re-scan on your next sweep.\n\nYour library index will remain intact.',
    'confirm': 'Clear DSP',
    'cancel': 'Cancel',
    'danger': true,
  },
  'maintenance.wipe_db': {
    'title': 'Wipe Library Database?',
    'message':
        'This will clear the search index and all metadata from the database. Your library is shared, so every song, playlist and play is deleted on every linked device too.\n\nIMPORTANT: Your music files will NOT be touched or deleted, on any device.',
    'confirm': 'Wipe Database',
    'cancel': 'Cancel',
    'danger': true,
  },
};
