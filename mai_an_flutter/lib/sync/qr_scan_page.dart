import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../ui/tokens.dart';
import 'p2p_link.dart';

/// Reads the Mac's pairing QR code (plan step A2) with the camera, and
/// pops with the [P2pPairCode] it found.
///
/// The camera is CameraX through the `camera` plugin, and the decoding is
/// maian_p2p's (rqrr): no Google Play services, no ML Kit. Android asks for
/// the camera permission here, the first time, and only here.
class QrScanPage extends StatefulWidget {
  const QrScanPage({super.key, required this.lib});
  final P2pLib lib;

  static Future<P2pPairCode?> open(BuildContext context, P2pLib lib) =>
      Navigator.of(context).push<P2pPairCode>(
        MaterialPageRoute(builder: (_) => QrScanPage(lib: lib)),
      );

  @override
  State<QrScanPage> createState() => _QrScanPageState();
}

class _QrScanPageState extends State<QrScanPage> {
  CameraController? _camera;
  String? _error;
  String? _hint;
  bool _scanning = false;
  bool _done = false;
  final _since = Stopwatch()..start();

  /// Frames are decoded at most this often (each takes tens of ms).
  static const _every = Duration(milliseconds: 200);

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  Future<void> _start() async {
    try {
      final cams = await availableCameras();
      if (cams.isEmpty) throw CameraException('none', 'No camera found.');
      final back = cams.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cams.first,
      );
      final c = CameraController(
        back,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );
      await c.initialize();
      if (!mounted) return unawaited(c.dispose());
      setState(() => _camera = c);
      await c.startImageStream(_onFrame);
    } on CameraException catch (e) {
      if (!mounted) return;
      setState(
        () => _error = e.code.contains('Denied') || e.code.contains('ermission')
            ? 'Mai An needs the camera to read the code on your computer. '
                  'Allow it in Android settings, then try again.'
            : "The camera didn't start: ${e.description ?? e.code}",
      );
    }
  }

  void _onFrame(CameraImage img) {
    if (_scanning || _done || _since.elapsed < _every) return;
    if (img.planes.isEmpty) return;
    _scanning = true;
    _since.reset();
    final y = img.planes.first;
    unawaited(
      widget.lib
          .qrScanAsync(y.bytes, img.width, img.height, y.bytesPerRow)
          .then(_onText, onError: (_) {})
          .whenComplete(() => _scanning = false),
    );
  }

  void _onText(String? text) {
    if (text == null || _done || !mounted) return;
    final code = P2pPairCode.parse(text);
    if (code == null) {
      setState(() => _hint = "That QR code isn't a Mai An pairing code.");
      return;
    }
    _done = true;
    unawaited(_camera?.stopImageStream().catchError((_) {}));
    Navigator.of(context).pop(code);
  }

  @override
  void dispose() {
    final c = _camera;
    _camera = null;
    unawaited(c?.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _camera;
    final body = _error != null
        ? Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Tokens.text, fontSize: 15),
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: openAppSettings,
                  child: const Text('Open settings'),
                ),
              ],
            ),
          )
        : c == null || !c.value.isInitialized
        ? const CircularProgressIndicator()
        : LayoutBuilder(
            builder: (context, box) {
              final side = box.biggest.shortestSide * 0.7;
              return Stack(
                alignment: Alignment.center,
                children: [
                  Center(child: CameraPreview(c)),
                  IgnorePointer(
                    child: Container(
                      width: side,
                      height: side,
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.white, width: 2),
                        borderRadius: BorderRadius.circular(18),
                      ),
                    ),
                  ),
                ],
              );
            },
          );
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: const Text("Scan your computer's code"),
      ),
      body: Column(
        children: [
          Expanded(child: Center(child: body)),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 28),
            child: Text(
              _hint ??
                  'On the computer, open Mai An Companion and choose "Pair with '
                      'QR code". This works from anywhere: the phone and the '
                      "computer don't need the same Wi-Fi.",
              textAlign: TextAlign.center,
              style: TextStyle(
                color: _hint != null ? Colors.amberAccent : Colors.white70,
                fontSize: 13.5,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
