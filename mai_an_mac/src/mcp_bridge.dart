import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'home.dart';

/// `maian mcp` (4.1, step 3.1): MCP over stdio for clients that start a
/// program (Claude Desktop, Claude Code), forwarded to the running
/// Companion's `/mcp` with the key from Settings → Other apps. Each line in
/// is one JSON-RPC message, each line out one answer; stdout carries
/// nothing else. The port and key are read again for every message, so the
/// Companion can restart under a running client.
Future<int> mcpBridge(
  MaiAnHome home, {
  int? port,
  Stream<List<int>>? input,
  IOSink? output,
  IOSink? log,
}) async {
  final out = output ?? stdout;
  final err = log ?? stderr;
  final http = HttpClient()..connectionTimeout = const Duration(seconds: 3);
  String? session;

  void answer(Object? msg) => out.writeln(jsonEncode(msg));
  void fail(Object? id, String why) {
    // Only requests are answered; a notification just goes.
    if (id == null) return;
    answer({
      'jsonrpc': '2.0',
      'id': id,
      'error': {'code': -32000, 'message': why},
    });
  }

  Future<void> forward(String line) async {
    Object? msg;
    try {
      msg = jsonDecode(line);
    } catch (_) {
      answer({
        'jsonrpc': '2.0',
        'id': null,
        'error': {'code': -32700, 'message': 'Not JSON'},
      });
      return;
    }
    final id = msg is Map ? msg['id'] : null;
    int? p = port;
    if (p == null) {
      try {
        p = int.parse(home.uiPortFile.readAsStringSync().trim());
      } catch (_) {
        return fail(
          id,
          'Mai An isn\'t running on this computer: open it first.',
        );
      }
    }
    String key;
    try {
      key = home.mcpKeyFile.readAsStringSync().trim();
    } catch (_) {
      return fail(
        id,
        'Other apps are turned off: turn them on in Mai An → Settings → '
        'AI Assistant.',
      );
    }
    try {
      final req = await http.postUrl(Uri.parse('http://127.0.0.1:$p/mcp'));
      req.headers
        ..set('authorization', 'Bearer $key')
        ..set('accept', 'application/json, text/event-stream')
        ..contentType = ContentType.json;
      if (session != null) req.headers.set('mcp-session-id', session!);
      final body = utf8.encode(line);
      req.contentLength = body.length;
      req.add(body);
      final resp = await req.close().timeout(const Duration(minutes: 2));
      final text = await utf8.decodeStream(resp);
      final sid = resp.headers.value('mcp-session-id');
      if (sid != null) session = sid;
      if (resp.statusCode == 202) return;
      if (resp.statusCode != 200) {
        String why;
        try {
          why = '${(jsonDecode(text) as Map)['error']}';
        } catch (_) {
          why = 'HTTP ${resp.statusCode}';
        }
        return fail(id, why);
      }
      // One line per message, however the server spaced it.
      answer(jsonDecode(text));
    } on SocketException {
      fail(id, 'Mai An isn\'t running on this computer: open it first.');
    } on TimeoutException {
      fail(id, 'Mai An didn\'t answer in time.');
    } catch (e) {
      err.writeln('maian mcp: $e');
      fail(id, 'Mai An couldn\'t be reached: $e');
    }
  }

  // In order: a client may send a request right after a notification.
  var chain = Future<void>.value();
  await for (final line
      in (input ?? stdin)
          .transform(utf8.decoder)
          .transform(const LineSplitter())) {
    if (line.trim().isEmpty) continue;
    chain = chain.then((_) => forward(line));
  }
  await chain;
  await out.flush();
  http.close(force: true);
  return 0;
}
