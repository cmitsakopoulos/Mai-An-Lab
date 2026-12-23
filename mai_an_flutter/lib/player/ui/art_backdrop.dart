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
  const ArtBackdrop({
    super.key,
    required this.path,
    required this.tint,
    this.next,
  });

  final String? path;

  /// The next song's cover, made ready in advance so that the change of song
  /// shows no gap.
  final String? next;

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

  /// The last few made: this song, the next, and the one before. Opening the
  /// player again starts with it.
  static final Map<String, ui.Image> _kept = {};
  static const _keeps = 3;

  @override
  void initState() {
    super.initState();
    _image = _kept[widget.path]?.clone();
    if (_image == null) _load();
    _prepare();
  }

  @override
  void didUpdateWidget(ArtBackdrop old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path) _load();
    if (old.next != widget.next) _prepare();
  }

  @override
  void dispose() {
    _ask++;
    _image?.dispose();
    _was?.dispose();
    super.dispose();
  }

  Future<void> _prepare() async {
    if (widget.next case final next? when !_kept.containsKey(next)) {
      (await _make(next))?.dispose();
    }
  }

  Future<void> _load() async {
    final n = ++_ask, path = widget.path;
    final ready = _kept[path]?.clone();
    if (ready != null) return _show(ready);
    final out = path == null || path.isEmpty ? null : await _make(path);
    if (!mounted || n != _ask) return out?.dispose();
    setState(() => _show(out));
  }

  void _show(ui.Image? image) {
    _was?.dispose();
    _was = _image;
    _image = image;
  }

  /// The blurred cover at [path], also kept for later. The caller owns the
  /// returned handle.
  static Future<ui.Image?> _make(String path) async {
    try {
      final codec = await ui.instantiateImageCodec(
        await File(path).readAsBytes(),
        targetWidth: _side.toInt(),
      );
      final art = (await codec.getNextFrame()).image;
      codec.dispose();
      final out = await _blur(art);
      art.dispose();
      _kept.remove(path)?.dispose();
      _kept[path] = out.clone();
      while (_kept.length > _keeps) {
        _kept.remove(_kept.keys.first)?.dispose();
      }
      return out;
    } on Object {
      return null;
    }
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
              duration: Tokens.motionSong,
              // The old one stays whole underneath, so there is no dip between.
              switchOutCurve: const Threshold(0),
              child: image == null
                  ? DecoratedBox(
                      key: const ValueKey('no cover'),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Color.alphaBlend(
                              widget.tint.withValues(alpha: 0.16),
                              bg,
                            ),
                            bg,
                          ],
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
