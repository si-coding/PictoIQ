import 'dart:typed_data';

import 'package:flutter/material.dart';

/// A photo that can be zoomed by pinching, by double tap, or with the zoom
/// buttons at the bottom right (zoom in, zoom out, fit to screen).
///
/// When [loadLarge] is given, [bytes] is shown at once and replaced by the
/// sharper picture when it has loaded.
class ZoomablePhoto extends StatefulWidget {
  const ZoomablePhoto({
    super.key,
    required this.bytes,
    this.loadLarge,
    this.onZoomChanged,
    this.maxScale = 8,
  });

  final Uint8List bytes;
  final Future<Uint8List?> Function()? loadLarge;

  /// Called when the photo becomes zoomed in or back to fit.
  final ValueChanged<bool>? onZoomChanged;
  final double maxScale;

  @override
  State<ZoomablePhoto> createState() => _ZoomablePhotoState();
}

class _ZoomablePhotoState extends State<ZoomablePhoto> {
  final TransformationController _controller = TransformationController();
  late Uint8List _shown = widget.bytes;
  Offset _tapAt = Offset.zero;
  Size _viewport = Size.zero;
  bool _zoomed = false;
  bool _loadingLarge = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onTransform);
    final load = widget.loadLarge;
    if (load != null) {
      _loadingLarge = true;
      load().then((large) {
        if (!mounted) return;
        setState(() {
          if (large != null) _shown = large;
          _loadingLarge = false;
        });
      }).catchError((Object _) {
        if (mounted) setState(() => _loadingLarge = false);
      });
    }
  }

  @override
  void didUpdateWidget(ZoomablePhoto oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.loadLarge == null && !identical(oldWidget.bytes, widget.bytes)) {
      _shown = widget.bytes;
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onTransform);
    _controller.dispose();
    super.dispose();
  }

  double get _scale => _controller.value.getMaxScaleOnAxis();

  void _onTransform() {
    final zoomed = _scale > 1.02;
    if (zoomed == _zoomed) return;
    setState(() => _zoomed = zoomed);
    widget.onZoomChanged?.call(zoomed);
  }

  /// Zooms to [target] times the fitted size, keeping the point at [focal]
  /// (in screen coordinates of this view) where it is.
  void _zoomTo(double target, Offset focal) {
    final scale = target.clamp(1.0, widget.maxScale).toDouble();
    if (scale <= 1.0 || _viewport.isEmpty) {
      _controller.value = Matrix4.identity();
      return;
    }
    final scene = _controller.toScene(focal);
    final width = _viewport.width;
    final height = _viewport.height;
    final dx = (focal.dx - scene.dx * scale).clamp(width * (1 - scale), 0.0);
    final dy = (focal.dy - scene.dy * scale).clamp(height * (1 - scale), 0.0);
    _controller.value = Matrix4.diagonal3Values(scale, scale, 1)
      ..setTranslationRaw(dx.toDouble(), dy.toDouble(), 0);
  }

  Offset get _centre => Offset(_viewport.width / 2, _viewport.height / 2);

  Widget _button(IconData icon, String tooltip, VoidCallback onPressed) =>
      Padding(
        padding: const EdgeInsets.only(left: 8),
        child: Material(
          color: Colors.black54,
          shape: const CircleBorder(),
          child: IconButton(
            icon: Icon(icon, color: Colors.white),
            tooltip: tooltip,
            onPressed: onPressed,
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      _viewport = constraints.biggest;
      return Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            onDoubleTapDown: (details) => _tapAt = details.localPosition,
            onDoubleTap: () => _zoomTo(_zoomed ? 1 : 2.5, _tapAt),
            child: InteractiveViewer(
              transformationController: _controller,
              minScale: 1,
              maxScale: widget.maxScale,
              // Panning only while zoomed in, so a swipe can still turn the
              // page in a gallery of photos.
              panEnabled: _zoomed,
              child: Center(
                child: Image.memory(
                  _shown,
                  fit: BoxFit.contain,
                  gaplessPlayback: true,
                  filterQuality: FilterQuality.high,
                ),
              ),
            ),
          ),
          if (_loadingLarge)
            const Positioned(
              left: 12,
              bottom: 20,
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          Positioned(
            right: 8,
            bottom: 8,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _button(
                  Icons.zoom_out,
                  'Zoom out',
                  () => _zoomTo(_scale / 1.7, _centre),
                ),
                _button(
                  Icons.zoom_in,
                  'Zoom in',
                  () => _zoomTo(_scale * 1.7, _centre),
                ),
                _button(
                  Icons.fit_screen,
                  'Fit to screen',
                  () => _zoomTo(1, _centre),
                ),
              ],
            ),
          ),
        ],
      );
    },
  );
}
