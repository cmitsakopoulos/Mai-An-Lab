import 'dart:async';
import 'package:flutter/material.dart';
import '../library/library_controller.dart';
import '../search/search_cards.dart';
import '../search/search_messages.dart';
import '../search/soulseek_query.dart';
import '../search/soulseek_query_ui.dart';
import '../ui/keyboard_guard.dart';
import '../ui/tokens.dart';
import 'soulseek_engine.dart';
import 'iphone_soulseek_transfer.dart';
import 'soulseek_models.dart';
import 'soulseek_results.dart';
import 'soulseek_session.dart';
import 'soulseek_chat_ui.dart';

class IPhoneDirectSearch extends StatefulWidget {
  const IPhoneDirectSearch({
    super.key,
    required this.session,
    required this.library,
    required this.play,
    this.defaultQuality,
    this.queryMemory,
  });
  final SoulseekSession session;
  final String? defaultQuality;
  final LibraryController library;
  final ValueChanged<String> play;

  /// Shared with the general Search for this app run; tests pass their own.
  final SoulseekQueryMemory? queryMemory;

  @override
  State<IPhoneDirectSearch> createState() => _DirectSearchState();
}

class _DirectSearchState extends State<IPhoneDirectSearch> {
  final query = TextEditingController();
  final scroll = ScrollController();
  StreamSubscription<SoulseekResponse>? subscription;
  var results = SoulseekResultSet(includeAllFiles: true);
  String status = '';
  bool retry = false;
  int generation = 0;
  late final route = widget.session.connectedRoute;
  late final memory = widget.queryMemory ?? SoulseekQueryMemory.shared;
  late final _spelling = SpellingVocabularyCache(memory: memory);

  /// The running search's control, null when none runs.
  DirectSearchControl? control;
  Timer? stopTimeout;
  bool stopping = false;

  /// What the last submission searched, the text as typed when tidying
  /// changed it, and "Did you mean?" choices for it (local only).
  String? searched;
  String? typed;
  bool asTypedOffered = false;

  /// What went to the engine for the last submission.
  String term = '';
  List<SpellingChoice> choices = const [];
  SpellingChoice? chosen;

  /// The submitted text had nothing to search for; nothing was sent.
  String? problem;
  bool problemTone = false;
  bool incomplete = false;
  List<String> hints = const [];

  bool get running => control != null;

  @override
  void dispose() {
    stopTimeout?.cancel();
    unawaited(subscription?.cancel());
    query.dispose();
    scroll.dispose();
    super.dispose();
  }

  bool current(int attempt) =>
      mounted &&
      generation == attempt &&
      route == widget.session.connectedRoute;

  /// One explicit submission: tidied under the one iPhone policy (unless
  /// [asTyped] or chosen before for this text), then one request.
  Future<void> search({
    String? text,
    bool asTyped = false,
    SpellingChoice? choice,
  }) async {
    final raw = (text ?? query.text).trim();
    if (raw.isEmpty || route != widget.session.connectedRoute) return;
    dropTextFocus();
    if (scroll.hasClients) scroll.jumpTo(0);
    if (asTyped) memory.keepAsTyped(raw);
    // A chosen spelling is searched exactly as shown on its button.
    final tidy = asTyped || choice != null || memory.asTyped(raw)
        ? verbatimSoulseekQuery(raw)
        : tidySoulseekQuery(raw);
    final attempt = ++generation;
    stopTimeout?.cancel();
    await subscription?.cancel();
    subscription = null;
    if (!current(attempt)) return;
    if (tidy.problem case final why?) {
      setState(() {
        control = null;
        stopping = false;
        results = SoulseekResultSet(includeAllFiles: true);
        retry = false;
        status = '';
        searched = typed = null;
        chosen = null;
        choices = const [];
        hints = const [];
        problem = why;
      });
      return;
    }
    final term = this.term = tidy.query;
    final next = DirectSearchControl();
    setState(() {
      control = next;
      stopping = false;
      results = SoulseekResultSet(includeAllFiles: true, countUsers: true);
      retry = false;
      problem = null;
      problemTone = false;
      incomplete = false;
      hints = const [];
      searched = tidy.wire;
      typed = tidy.showsChange ? tidy.original : null;
      asTypedOffered = tidy.offersAsTyped;
      choices = const [];
      chosen = choice;
      status = 'Sending your search…';
    });
    unawaited(_loadSpelling(term, attempt));

    try {
      final stream = await widget.session.search(term, control: next);
      if (!current(attempt)) {
        await stream.listen(null).cancel();
        return;
      }
      setState(() => status = _runningLine());
      subscription = stream.listen(
        (response) {
          if (!current(attempt)) return;
          setState(() {
            results.add(response);
            if (!stopping) status = _runningLine();
          });
          if (results.full) _stop(SearchStop.cap);
        },
        onError: (Object error) => _finish(attempt, term, next, error),
        cancelOnError: true,
        onDone: () => _finish(attempt, term, next),
      );
    } catch (error) {
      _finish(attempt, term, next, error, false);
    }
  }

  String _runningLine() => soulseekSearchMessage(
    running: true,
    people: results.responseCount,
    files: results.fileCount,
  ).line;

  void _finish(
    int attempt,
    String term,
    DirectSearchControl control, [
    Object? error,
    bool sent = true,
  ]) {
    if (!current(attempt) || !identical(this.control, control)) return;
    stopTimeout?.cancel();
    setState(() {
      final people = results.responseCount;
      final files = results.fileCount;
      final partial =
          error is SoulseekSearchIncomplete && (people > 0 || error.answered);
      final stopped = control.stopped || control.requested == SearchStop.stop;
      incomplete = partial || control.incomplete;
      this.control = null;
      stopping = false;
      retry = error != null || control.truncated || files == 0 || stopped;
      problemTone = error != null && !partial;
      status = error != null && !partial
          ? sent
                ? error is SoulseekSearchIncomplete
                      ? 'Replies were incomplete. This iPhone was busy.'
                      : 'The search stopped early: $error'
                : "Couldn't send the search: $error"
          : soulseekSearchMessage(
              running: false,
              people: people,
              files: files,
              incomplete: incomplete,
              stopped: stopped,
              truncated: control.truncated,
              locked: control.locked,
            ).line;
      final quiet =
          error == null &&
          people == 0 &&
          !stopped &&
          !control.truncated &&
          !incomplete;
      if (quiet) status = soulseekQuietNote(term);
      hints = soulseekSearchHints(locked: files > 0 ? control.locked : 0);
      if (chosen case final c? when files > 0 && c.query == term) {
        memory.rememberChoice(c.from, c.query);
      }
    });
  }

  /// Stop keeps what already arrived, like the general Search: the engine
  /// drains accepted replies, bounded to three seconds.
  void _stop([SearchStop reason = SearchStop.stop]) {
    final c = control;
    if (c == null || stopping) return;
    final attempt = generation;
    final canDrain = c.send != null;
    c.request(reason);
    setState(() {
      stopping = true;
      if (reason == SearchStop.stop) status = 'Stopping…';
    });
    if (canDrain) {
      stopTimeout = Timer(const Duration(seconds: 3), () {
        if (!current(attempt) || !identical(control, c)) return;
        c.incomplete = true;
        unawaited(subscription?.cancel());
        _finish(attempt, term, c);
      });
      return;
    }
    unawaited(subscription?.cancel());
    _finish(attempt, term, c);
  }

  Future<void> _loadSpelling(String term, int attempt) async {
    final vocabulary = await _spelling.of(() async => widget.library.allTracks);
    if (!current(attempt)) return;
    final found = spellingChoices(term, vocabulary, memory: memory);
    if (found.isNotEmpty) setState(() => choices = found);
  }

  void _choose(SpellingChoice choice) {
    query.text = choice.query;
    query.selection = TextSelection.collapsed(offset: choice.query.length);
    unawaited(search(choice: choice));
  }

  void _searchAsTyped() {
    final text = typed;
    if (text == null) return;
    unawaited(search(text: text, asTyped: true));
  }

  Future<void> download(Map<String, Object?> item) async {
    if (route == null || route != widget.session.connectedRoute) return;
    await downloadIPhoneResult(
      context,
      widget.session,
      item,
      widget.defaultQuality,
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      titleSpacing: 0,
      title: const Text('Public Search', style: TextStyle(fontSize: 17)),
      actions: [
        ListenableBuilder(
          listenable: Listenable.merge([
            widget.session.listenable,
            widget.session.chat.listenable,
          ]),
          builder: (context, _) {
            final session = widget.session;
            if (route == null ||
                route != session.connectedRoute ||
                !session.communityAvailable) {
              return const SizedBox.shrink();
            }
            final unread = session.chat.badgeCount;
            final icon = Badge(
              isLabelVisible: unread > 0,
              label: Text('$unread'),
              child: const Icon(Icons.forum_outlined),
            );
            void open() {
              dropTextFocus();
              unawaited(openIPhoneCommunity(context, session));
            }

            return Semantics(
              button: true,
              label: 'Community',
              value: unread > 0 ? '$unread new' : null,
              excludeSemantics: true,
              onTap: open,
              child: MediaQuery.textScalerOf(context).scale(14) > 17
                  ? IconButton(
                      tooltip: 'Community',
                      icon: icon,
                      onPressed: open,
                    )
                  : TextButton.icon(
                      onPressed: open,
                      icon: icon,
                      label: const Text('Community'),
                    ),
            );
          },
        ),
      ],
    ),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: widget.session.listenable,
        builder: (context, _) {
          final online =
              route != null && widget.session.connectedRoute == route;
          final tracks = online
              ? results.tracks
              : const <Map<String, Object?>>[];
          return ListView.builder(
            controller: scroll,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            // SafeArea keeps the home indicator clear; the extra space keeps
            // the last row above it with room to tap.
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            itemCount: tracks.length + 2,
            itemBuilder: (context, index) {
              if (index == tracks.length + 1) {
                return IPhoneSoulseekTransfers(
                  session: widget.session,
                  library: widget.library,
                  play: widget.play,
                );
              }
              if (index == 0) {
                final notes = SoulseekQueryNotes(
                  searched: typed == null ? null : searched,
                  typed: typed,
                  onSearchAsTyped: asTypedOffered ? _searchAsTyped : null,
                  choices: choices,
                  onChoose: _choose,
                  hints: running ? const [] : hints,
                );
                // Extra detail must not push answers off a small screen.
                // Keep incomplete results, failures and retries explicit.
                final compact =
                    tracks.isNotEmpty &&
                    !running &&
                    !retry &&
                    !problemTone &&
                    !incomplete &&
                    MediaQuery.textScalerOf(context).scale(16) > 20;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (online) ...[
                      TextField(
                        controller: query,
                        autocorrect: false,
                        decoration: InputDecoration(
                          labelText: 'Soulseek',
                          suffixIcon: compact
                              ? IconButton(
                                  icon: const Icon(Icons.search),
                                  tooltip: 'Search',
                                  onPressed: () => unawaited(search()),
                                )
                              : null,
                        ),
                        textInputAction: TextInputAction.search,
                        onSubmitted: (_) => unawaited(search()),
                      ),
                      if (!compact)
                        Wrap(
                          spacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            TextButton.icon(
                              onPressed: () => unawaited(search()),
                              icon: const Icon(Icons.search),
                              label: Text(retry ? 'Try again' : 'Search'),
                            ),
                            if (running)
                              TextButton.icon(
                                onPressed: stopping ? null : _stop,
                                icon: const Icon(Icons.stop_rounded),
                                label: const Text('Stop'),
                              ),
                          ],
                        ),
                      if (problem case final why?)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Semantics(liveRegion: true, child: Text(why)),
                        ),
                      if (compact)
                        ExpansionTile(
                          key: ValueKey(generation),
                          tilePadding: EdgeInsets.zero,
                          title: Semantics(
                            liveRegion: true,
                            child: Text(
                              tracks.length == 1
                                  ? '1 file'
                                  : '${tracks.length} files',
                              semanticsLabel: '$status. Search details',
                            ),
                          ),
                          children: [Text(status), notes],
                        )
                      else ...[
                        if (status.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Semantics(
                              liveRegion: true,
                              child: Text(
                                status,
                                style: problemTone
                                    ? TextStyle(
                                        color: context.status(
                                          const Color(0xFFFF6B6B),
                                        ),
                                      )
                                    : null,
                              ),
                            ),
                          ),
                        notes,
                      ],
                    ] else
                      Text(
                        widget.session.note ??
                            'The session ended. Go back to start a session.',
                      ),
                  ],
                );
              }
              final item = tracks[index - 1];
              return SearchResultRow(
                item: item,
                depth: 0,
                selectionMode: false,
                selected: false,
                expanded: false,
                loadingChildren: false,
                loadingMore: false,
                playing: false,
                previewState: 'idle',
                onTap: () => download(item),
                onDownload: () => download(item),
                onLongPress: () => widget.session.communityAvailable
                    ? showSoulseekUserSheet(
                        context,
                        widget.session,
                        item['username'] as String,
                      )
                    : null,
                onLoadMore: () {},
              );
            },
          );
        },
      ),
    ),
  );
}
