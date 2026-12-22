import 'engine.dart';
import 'models.dart';
import 'results.dart';

/// One vocabulary for what Search and downloads say (5.2 M): each
/// situation is one line and at most one action. The phone's rows, the
/// downloads list and its notifications use these, and the Companion page
/// gets the same strings through the RPC instead of its own copies.

/// The one thing a message offers to do.
enum MessageAction {
  none(''),

  /// D9: the next source for that file, by hand only.
  trySomeoneElse('Try someone else'),
  stop('Stop'),
  getAgain('Get again'),
  goOnline('Go online'),

  /// Opens the phone's VPN settings (or says which VPN is missing).
  checkVpn('Check VPN'),
  saveToWishlist('Save to wishlist'),

  /// O5: the chosen device can't; run it here instead.
  downloadHere('Download on this phone instead'),
  dismiss('Dismiss');

  const MessageAction(this.label);
  final String label;
}

/// How a message is drawn: a working row, a problem (red, loud) or done.
enum MessageTone { working, waiting, problem, done, quiet }

class SearchMessage {
  const SearchMessage(this.line, this.tone, [this.action = MessageAction.none]);

  final String line;
  final MessageTone tone;
  final MessageAction action;

  bool get loud => tone == MessageTone.problem;

  Map<String, Object?> toJson() => {
    'line': line,
    'tone': tone.name,
    if (action != MessageAction.none) 'action': action.name,
    if (action != MessageAction.none) 'actionLabel': action.label,
  };

  @override
  bool operator ==(Object other) =>
      other is SearchMessage &&
      other.line == line &&
      other.tone == tone &&
      other.action == action;

  @override
  int get hashCode => Object.hash(line, tone, action);

  @override
  String toString() =>
      '$line [${tone.name}${action == MessageAction.none ? '' : ', ${action.label}'}]';
}

/// Why a download failed, from the engine's message.
enum FailureCause {
  peerOffline('they went offline'),
  refused('they refused'),
  tooMany('they allow fewer files at once'),
  notShared("they don't share it any more"),
  noAnswer("they didn't answer"),
  badSize("their file isn't the size it said"),
  noSpace('not enough free space on this phone'),
  notConnected("Soulseek wasn't connected"),
  tooBig('the file is bigger than 4 GB'),
  vpn('the VPN dropped'),
  other('');

  const FailureCause(this.why);

  /// Lower case, to follow "Couldn't get it from X: ".
  final String why;

  /// Read from what the engine said (soulseek_engine Session.cs
  /// DownloadFailure and the checks before a download starts).
  static FailureCause of(String? message) {
    final m = (message ?? '').toLowerCase();
    if (m.isEmpty) return other;
    if (m.contains('offline')) return peerOffline;
    if (m.contains('too many')) return tooMany;
    if (m.contains('not shared') || m.contains('file not found')) {
      return notShared;
    }
    if (m.contains('refused') ||
        m.contains('rejected') ||
        m.contains('banned')) {
      return refused;
    }
    if (m.contains("didn't answer") || m.contains('timed out')) return noAnswer;
    if (m.contains('size it said') || m.contains('size mismatch')) {
      return badSize;
    }
    if (m.contains('free storage') || m.contains('no space')) return noSpace;
    if (m.contains('not connected')) return notConnected;
    if (m.contains('4 gb')) return tooBig;
    if (m.contains('vpn')) return vpn;
    return other;
  }

  /// Another peer could fix it (offered: Try someone else).
  bool get anotherPeerHelps => switch (this) {
    noSpace || notConnected || tooBig || vpn => false,
    _ => true,
  };
}

/// No bytes for this long while transferring: "Stalled" (no automatic
/// switch, D9).
const kStalledAfter = Duration(seconds: 60);

/// Display only. The journal and engine always use the exact byte count.
String transferSize(int bytes) {
  if (bytes <= 0) return 'Size unknown';
  if (bytes < 1024) return bytes == 1 ? '1 byte' : '$bytes bytes';
  return SoulseekResultSet.formatSize(bytes);
}

String pausedDownload(SoulseekTransfer t) {
  if (t.bytes <= 0) return 'Paused before the download started.';
  final received = transferSize(t.bytes);
  if (t.file.size <= 0) return 'Paused after $received.';
  return 'Paused at $received of ${transferSize(t.file.size)}.';
}

/// One Soulseek download's line and action. [now] and [lastBytesAt] tell a
/// transfer that stopped moving; [savedAs] says where and in what format a
/// finished file is ("on this phone · FLAC").
SearchMessage transferMessage(
  SoulseekTransfer t, {
  DateTime? now,
  DateTime? lastBytesAt,
  String? savedAs,
}) {
  final user = t.username;
  switch (t.state) {
    case TransferState.requested:
      return SearchMessage(
        'Asking $user…',
        MessageTone.waiting,
        MessageAction.trySomeoneElse,
      );
    case TransferState.queuedRemotely:
      final pos = t.queuePosition;
      return SearchMessage(
        pos == null || pos <= 0
            ? "In $user's queue"
            : "In $user's queue, position $pos",
        MessageTone.waiting,
        MessageAction.trySomeoneElse,
      );
    case TransferState.transferring:
      if (t.filing) {
        return const SearchMessage(
          'Saving file…',
          MessageTone.working,
          MessageAction.stop,
        );
      }
      if (now != null &&
          lastBytesAt != null &&
          now.difference(lastBytesAt) >= kStalledAfter) {
        return SearchMessage(
          'Stalled: nothing from $user for a minute',
          MessageTone.problem,
          MessageAction.trySomeoneElse,
        );
      }
      if (t.file.size <= 0) {
        return SearchMessage(
          t.bytes > 0
              ? '${transferSize(t.bytes)} received from $user'
              : 'Downloading from $user…',
          MessageTone.working,
          MessageAction.stop,
        );
      }
      return SearchMessage(
        '${(t.progress * 100).toStringAsFixed(0)}% of '
        '${transferSize(t.file.size)} from $user',
        MessageTone.working,
        MessageAction.stop,
      );
    case TransferState.completed:
      return SearchMessage(
        savedAs == null ? 'Saved' : 'Saved $savedAs',
        MessageTone.done,
      );
    case TransferState.failed:
      final cause = FailureCause.of(t.message);
      final why = cause == FailureCause.other
          ? (t.message?.trim().isNotEmpty ?? false)
                ? t.message!.trim()
                : 'no reason given'
          : cause.why;
      return SearchMessage(
        "Couldn't get it from $user: $why",
        MessageTone.problem,
        cause.anotherPeerHelps
            ? MessageAction.trySomeoneElse
            : MessageAction.dismiss,
      );
    case TransferState.cancelled:
      return const SearchMessage(
        'Stopped',
        MessageTone.quiet,
        MessageAction.getAgain,
      );
    case TransferState.paused:
      return const SearchMessage(
        'Paused while Soulseek is offline; it continues when you go online',
        MessageTone.waiting,
        MessageAction.goOnline,
      );
  }
}

/// The OS notification for downloads that failed from one peer (D9:
/// loud, never retried on its own).
({String title, String body}) failureNotice(
  String user,
  List<SoulseekTransfer> failed,
) {
  final n = failed.length;
  final causes = {for (final t in failed) FailureCause.of(t.message)};
  final why = causes.length == 1 && causes.first != FailureCause.other
      ? causes.first.why
      : 'see Downloads for why';
  return (
    title: n == 1
        ? "Couldn't get a file from $user"
        : "Couldn't get $n files from $user",
    body:
        '${why[0].toUpperCase()}${why.substring(1)}. '
        'Nothing is retried on its own: open Downloads to try someone else.',
  );
}

/// When the engine ends the session.
SearchMessage engineEndMessage(EngineEnd end) => switch (end.reason) {
  EngineEndReason.network => const SearchMessage(
    'Your VPN dropped, so Soulseek went offline',
    MessageTone.problem,
    MessageAction.checkVpn,
  ),
  EngineEndReason.disconnected => const SearchMessage(
    'The Soulseek connection ended',
    MessageTone.problem,
    MessageAction.goOnline,
  ),
  EngineEndReason.vpnChanged => const SearchMessage(
    'Your VPN changed, so Soulseek went offline',
    MessageTone.problem,
    MessageAction.checkVpn,
  ),
  EngineEndReason.background => const SearchMessage(
    'Soulseek went offline in the background',
    MessageTone.quiet,
  ),
  EngineEndReason.kicked => SearchMessage(
    'The Soulseek server ended the login'
    '${end.message == null || end.message!.isEmpty ? '' : ': ${end.message}'}',
    MessageTone.problem,
    MessageAction.goOnline,
  ),
  EngineEndReason.died => const SearchMessage(
    'The Soulseek engine stopped unexpectedly',
    MessageTone.problem,
    MessageAction.goOnline,
  ),
  EngineEndReason.drained => const SearchMessage(
    'No downloads are running, so Soulseek went offline',
    MessageTone.quiet,
  ),
};

/// The header banner while Soulseek answers arrive, and after (M2).
SearchMessage soulseekSearchMessage({
  required bool running,
  required int people,
  required int files,

  /// The other app the search ran through (5.2 D23), e.g. the Mac's name.
  String? through,

  /// Some replies could not reach this device (its connections were full).
  bool incomplete = false,
  bool stopped = false,
  bool truncated = false,
  int? locked,
}) {
  String n(int v, String one) => '$v ${v == 1 ? one : '${one}s'}';
  final peopleWord = people == 1 ? '1 person' : '$people people';
  final via = through == null ? '' : ' through $through';
  if (running) {
    return SearchMessage(
      people == 0
          ? 'Asking Soulseek$via…'
          : 'Asking Soulseek$via… $peopleWord, ${n(files, 'file')}',
      MessageTone.working,
      MessageAction.stop,
    );
  }
  final unavailable = people > 0 && files == 0 && locked != null;
  if (stopped || truncated || unavailable) {
    return SearchMessage(
      [
        if (stopped) 'Search stopped.',
        if (truncated) 'Result limit reached.',
        if (people > 0) '$peopleWord answered.',
        if (unavailable)
          locked > 0
              ? 'Only locked files were shared.'
              : 'No usable files were shared.',
        if (incomplete) 'Replies were incomplete.',
      ].join(' '),
      MessageTone.waiting,
    );
  }
  return SearchMessage(
    people == 0
        ? locked != null
              ? 'No replies received this time.'
              : 'Done$via: nobody answered'
        : incomplete
        ? 'Done$via: $peopleWord answered · some replies could not reach '
              'this iPhone, search again for more'
        : 'Done$via: $peopleWord answered',
    MessageTone.done,
  );
}

/// A quiet Direct window cannot establish what other people are sharing.
SearchMessage noAnswersMessage(
  String query, {
  bool direct = false,
}) => SearchMessage(
  direct
      ? 'Save this search to check for matches later.'
      : 'Nobody shared anything matching “$query”. Try fewer words, without a '
            'year or format.',
  MessageTone.quiet,
  MessageAction.saveToWishlist,
);

/// What the ⓘ next to a detail explains (M5), Settings' info pattern:
/// detail label → (sheet title, paragraphs split on blank lines).
const kSearchInfo = <String, (String, String)>{
  'Quality': (
    'Lossless and bitrate',
    'Lossless files (FLAC, ALAC, WAV) keep everything the recording has. '
        'Bit depth and sample rate say how much: 16-bit/44.1 kHz is CD '
        'quality; more is Hi-Res.\n\n'
        'Lossy files (MP3, AAC, OGG) are smaller. Their bitrate in kbps says '
        'how much was kept: 320 is the most an MP3 holds; below 192 you may '
        'hear it.\n\n'
        'Converting never makes a file better than its source.',
  ),
  'Their queue': (
    'Queues and free slots',
    'Each person on Soulseek sends a few files at a time. A free slot means '
        'yours can start now.\n\n'
        'Otherwise you wait in their queue; the number is how many are ahead '
        'of you. A long queue can take hours, and nothing is retried on its '
        'own: if it stalls or fails, Try someone else asks another person '
        'who has the same file.',
  ),
  'Speed': (
    'Upload speed',
    "The speed this person's client says it uploads at. It's a guide, "
        'not a promise: their connection and everyone else they are sending '
        'to share it.',
  ),
  'Tier': (
    'Download quality',
    'High, CD Quality and Hi-Res are what you end up with, whatever the '
        'source.\n\n'
        'On Soulseek, the best '
        'copy that matches is picked; if only lossless is found for High, it '
        'is downloaded and converted to AAC 320, and the converted file is '
        'the download.',
  ),
  'Runs on': (
    'Where a download runs',
    'A download can run on this phone, on your computer or on the server. '
        'Search always stays here; only the download moves.\n\n'
        'Each device downloads behind the VPN it already runs, and stops at '
        'once if that VPN drops. A Soulseek download on another device logs '
        'that device in for the job only, after this phone logs out.',
  ),
  'Sources': (
    'Same release from several people',
    'Files with the same names, count, sizes (within a few percent) and '
        'format are one result. The best source is picked: the one that '
        'matches your quality, then a free slot, a short queue, speed.\n\n'
        'Choose source lets you pick another one yourself.',
  ),
};
