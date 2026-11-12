import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

/// Paints a still [painter] once into a GPU image and draws that image on
/// every frame after: the theme scenes' still layers (sky, sea, sand; the
/// grid floor) cost the head unit one textured quad a frame, not their
/// gradients, paths and masks. The image is redrawn only when the painter
/// says so ([CustomPainter.shouldRepaint]), the size or the pixel ratio
/// changes. Its own repaint boundary: nothing painted over it repaints it.
class CachedPaint extends LeafRenderObjectWidget {
  const CachedPaint({super.key, required this.painter});

  /// A still painter (no repaint listenable).
  final CustomPainter painter;

  @override
  RenderObject createRenderObject(BuildContext context) => RenderCachedPaint(
      painter, MediaQuery.maybeDevicePixelRatioOf(context) ?? 1);

  @override
  void updateRenderObject(
      BuildContext context, RenderCachedPaint renderObject) {
    renderObject
      ..painter = painter
      ..pixelRatio = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;
  }
}

class RenderCachedPaint extends RenderBox {
  RenderCachedPaint(this._painter, this._pixelRatio);

  CustomPainter _painter;
  double _pixelRatio;
  ui.Image? _image;

  CustomPainter get painter => _painter;
  set painter(CustomPainter p) {
    if (identical(p, _painter)) return;
    final old = _painter;
    _painter = p;
    if (p.runtimeType != old.runtimeType || p.shouldRepaint(old)) _drop();
  }

  double get pixelRatio => _pixelRatio;
  set pixelRatio(double r) {
    if (r == _pixelRatio) return;
    _pixelRatio = r;
    _drop();
  }

  void _drop() {
    _image?.dispose();
    _image = null;
    markNeedsPaint();
  }

  @override
  bool get isRepaintBoundary => true;

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void performResize() {
    final was = hasSize ? size : null;
    super.performResize();
    if (was != size) _drop();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (size.isEmpty) return;
    var image = _image;
    if (image == null) {
      final w = (size.width * _pixelRatio).ceil();
      final h = (size.height * _pixelRatio).ceil();
      final rec = ui.PictureRecorder();
      final canvas = Canvas(rec)..scale(_pixelRatio);
      _painter.paint(canvas, size);
      final picture = rec.endRecording();
      image = _image = picture.toImageSync(w, h);
      picture.dispose();
    }
    context.canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      offset & Size(image.width / _pixelRatio, image.height / _pixelRatio),
      Paint()..filterQuality = FilterQuality.none,
    );
  }

  @override
  void dispose() {
    _image?.dispose();
    _image = null;
    super.dispose();
  }
}
