import 'dart:async';
import 'package:flutter/material.dart';
import '../library/library_controller.dart';
import '../search/search_cards.dart';
import '../search/search_messages.dart';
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
  });
  final SoulseekSession session;
  final String? defaultQuality;
  final LibraryController library;
  final ValueChanged<String> play;

  @override
  State<IPhoneDirectSearch> createState() => _DirectSearchState();
}

class _DirectSearchState extends State<IPhoneDirectSearch> {
  final query = TextEditingController();
  StreamSubscription<SoulseekResponse>? subscription;
  var results = SoulseekResultSet(includeAllFiles: true);
  String status = '';
  bool retry = false;
  int generation = 0;
  late final route = widget.session.connectedRoute;

  @override
  void dispose() {
    unawaited(subscription?.cancel());
    query.dispose();
    super.dispose();
  }

  Future<void> search() async {
    final term = query.text.trim();
    if (term.isEmpty || route != widget.session.connectedRoute) return;
    final attempt = ++generation;
    bool current() =>
        mounted &&
        generation == attempt &&
        route == widget.session.connectedRoute;
    await subscription?.cancel();
    if (!current()) return;
    final control = DirectSearchControl();
    setState(() {
      results = SoulseekResultSet(includeAllFiles: true, countUsers: true);
      retry = false;
      status = 'Searching…';
    });
    void finish([Object? error]) {
      if (!current()) return;
      setState(() {
        final partial =
            error is SoulseekSearchIncomplete && results.responseCount > 0;
        retry = error != null || control.truncated || results.fileCount == 0;
        status = error != null && !partial
            ? 'Search ended: $error'
            : soulseekSearchMessage(
                running: false,
                people: results.responseCount,
                files: results.fileCount,
                incomplete: partial,
                truncated: control.truncated,
                locked: control.locked,
              ).line;
      });
    }

    try {
      final stream = await widget.session.search(term, control: control);
      if (!current()) {
        await stream.listen(null).cancel();
        return;
      }
      subscription = stream.listen(
        (response) {
          if (current()) setState(() => results.add(response));
        },
        onError: (Object error) => finish(error),
        cancelOnError: true,
        onDone: finish,
      );
    } catch (error) {
      finish(error);
    }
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
    appBar: AppBar(title: const Text('Soulseek on this iPhone')),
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
            padding: const EdgeInsets.all(16),
            itemCount: tracks.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (online) ...[
                      TextField(
                        controller: query,
                        decoration: const InputDecoration(
                          labelText: 'Search public Soulseek',
                        ),
                        textInputAction: TextInputAction.search,
                        onSubmitted: (_) => search(),
                      ),
                      TextButton.icon(
                        onPressed: search,
                        icon: const Icon(Icons.search),
                        label: Text(retry ? 'Try again' : 'Search'),
                      ),
                      if (status.isNotEmpty)
                        Semantics(liveRegion: true, child: Text(status)),
                    ] else
                      Text(
                        widget.session.note ??
                            'The session ended. Go back to start a session.',
                      ),
                    if (online && widget.session.communityAvailable)
                      SoulseekChatSection(session: widget.session),
                    IPhoneSoulseekTransfers(
                      session: widget.session,
                      library: widget.library,
                      play: widget.play,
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
