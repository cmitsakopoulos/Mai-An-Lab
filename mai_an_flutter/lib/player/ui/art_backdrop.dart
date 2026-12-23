import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../ui/tokens.dart';

/// The cover, blurred into a soft background.
///
/// The blur is worked out once per cover, into an image of 96 pixels a side,
/// and then drawn like any picture. A live blur of the whole screen would be
/// computed again on every frame, for as long as anything on the page moves.
class ArtBackdrop extends StatefulWidget {
  const ArtBackdrop({super.key, required this.path, required this.tint});

  final String? path;

  /// The colour at the top when there is no cover.
  final Color tint;

  @override
  State<ArtBackdrop> createState() => _ArtBackdropState();
}

class _ArtBackdropState extends State<ArtBackdrop> {
  static const _side = 96.0;

  /// About 48 px on a phone's full height.
  static const _sigma = 5.2;

  ui.Image? _image;

  /// The one before, still on screen while the new one fades in.
  ui.Image? _was;
  int _ask = 0;

  /// The last one made, so opening the player again starts with it.
  static String? _keptPath;
  static ui.Image? _kept;

  @override
  void initState() {
    super.initState();
    if (widget.path == _keptPath) _image = _kept?.clone();
    if (_image == null) _load();
  }

  @override
  void didUpdateWidget(ArtBackdrop old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path) _load();
  }

  @override
  void dispose() {
    _ask++;
    _image?.dispose();
    _was?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final n = ++_ask, path = widget.path;
    ui.Image? out;
    if (path != null && path.isNotEmpty) {
      try {
        final codec = await ui.instantiateImageCodec(
          await File(path).readAsBytes(),
          targetWidth: _side.toInt(),
        );
        final art = (await codec.getNextFrame()).image;
        codec.dispose();
        out = await _blur(art);
        art.dispose();
      } on Object {
        out = null;
      }
    }
    if (!mounted || n != _ask) return out?.dispose();
    if (out != null) {
      _kept?.dispose();
      _kept = out.clone();
      _keptPath = path;
    }
    _was?.dispose();
    _was = _image;
    setState(() => _image = out);
  }

  static Future<ui.Image> _blur(ui.Image art) async {
    final recorder = ui.PictureRecorder();
    const box = Rect.fromLTWH(0, 0, _side, _side);
    Canvas(recorder, box).drawImageRect(
      art,
      Rect.fromLTWH(0, 0, art.width.toDouble(), art.height.toDouble()),
      box,
      Paint()
        ..imageFilter = ui.ImageFilter.blur(
          sigmaX: _sigma,
          sigmaY: _sigma,
          tileMode: TileMode.mirror,
        ),
    );
    final picture = recorder.endRecording();
    final out = await picture.toImage(_side.toInt(), _side.toInt());
    picture.dispose();
    return out;
  }

  static const _fade = Duration(milliseconds: 420);

  @override
  Widget build(BuildContext context) {
    final bg = context.tones.bg;
    final image = _image;
    return IgnorePointer(
      child: RepaintBoundary(
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: bg),
            AnimatedSwitcher(
              duration: _fade,
              child: image == null
                  ? DecoratedBox(
                      key: const ValueKey('no cover'),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [widget.tint.withValues(alpha: 0.16), bg],
                        ),
                      ),
                      child: const SizedBox.expand(),
                    )
                  : RawImage(
                      key: ObjectKey(image),
                      image: image,
                      fit: BoxFit.cover,
                      width: double.infinity,
                      height: double.infinity,
                      filterQuality: FilterQuality.medium,
                    ),
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const [0.0, 0.48, 1.0],
                  colors: [
                    bg.withAlpha(0x88),
                    bg.withAlpha(0xB8),
                    bg.withAlpha(0xEC),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
