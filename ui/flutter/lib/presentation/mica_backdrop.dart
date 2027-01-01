import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:fluent_ui/fluent_ui.dart';

/// Where the window sits on its monitor, in physical pixels. The native runner
/// reports it so the wallpaper can be drawn at the matching offset.
@immutable
class MicaGeometry {
  const MicaGeometry({
    required this.originX,
    required this.originY,
    required this.monitorX,
    required this.monitorY,
    required this.monitorWidth,
    required this.monitorHeight,
  });

  final int originX, originY, monitorX, monitorY, monitorWidth, monitorHeight;

  static MicaGeometry? parse(Object? raw) {
    if (raw is! List || raw.length < 6 || raw.any((e) => e is! int)) {
      return null;
    }
    final v = raw.cast<int>();
    if (v[4] <= 0 || v[5] <= 0) return null;
    return MicaGeometry(
      originX: v[0],
      originY: v[1],
      monitorX: v[2],
      monitorY: v[3],
      monitorWidth: v[4],
      monitorHeight: v[5],
    );
  }

  @override
  bool operator ==(Object other) =>
      other is MicaGeometry &&
      originX == other.originX &&
      originY == other.originY &&
      monitorX == other.monitorX &&
      monitorY == other.monitorY &&
      monitorWidth == other.monitorWidth &&
      monitorHeight == other.monitorHeight;

  @override
  int get hashCode => Object.hash(
    originX,
    originY,
    monitorX,
    monitorY,
    monitorWidth,
    monitorHeight,
  );
}

/// Mica Base replicated using Microsoft's WinUI 3 MicaController recipe:
///   1. Desktop wallpaper heavily blurred (aligned to window position).
///   2. Luminosity blend (`BlendMode.luminosity`, opacity 1.0) using the theme
///      tint color so black or neon wallpaper regions stay even & matte.
///   3. Normal tint overlay (`TintOpacity`: 0.50 light / 0.80 dark).
///   4. Solid fallback color when the window is inactive.
/// Drawn entirely in Flutter so Win32 window animations, rounded corners,
/// Snap Layouts and caption buttons remain untouched.
class MicaBackdrop extends StatelessWidget {
  const MicaBackdrop({
    super.key,
    required this.path,
    required this.geometry,
    required this.base,
    required this.dark,
    required this.active,
    required this.child,
  });

  final String? path;
  final ValueListenable<MicaGeometry?> geometry;
  final Color base;
  final bool dark, active;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.devicePixelRatioOf(context);
    final reduced = MediaQuery.disableAnimationsOf(context);
    final tintColor = dark ? const Color(0xFF202020) : const Color(0xFFF3F3F3);
    // Official Windows 11 MicaController Base TintOpacity values.
    final tintOverlay = tintColor.withValues(alpha: dark ? 0.80 : 0.50);
    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: tintColor),
        if (path != null)
          AnimatedOpacity(
            opacity: active ? 1.0 : 0.0,
            duration: reduced
                ? Duration.zero
                : const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ValueListenableBuilder<MicaGeometry?>(
                  valueListenable: geometry,
                  builder: (context, g, _) {
                    if (g == null) return const SizedBox.shrink();
                    final width = g.monitorWidth / scale;
                    final height = g.monitorHeight / scale;
                    return ClipRect(
                      child: OverflowBox(
                        alignment: Alignment.topLeft,
                        minWidth: width,
                        maxWidth: width,
                        minHeight: height,
                        maxHeight: height,
                        child: Transform.translate(
                          offset: Offset(
                            -(g.originX - g.monitorX) / scale,
                            -(g.originY - g.monitorY) / scale,
                          ),
                          child: _Wallpaper(
                            path: path!,
                            size: Size(width, height),
                            tint: tintColor,
                          ),
                        ),
                      ),
                    );
                  },
                ),
                ColoredBox(color: tintOverlay),
              ],
            ),
          ),
        child,
      ],
    );
  }
}

// The desktop is stationary within its monitor. Blur once at the resolution
// of the wallpaper sample, then move the small image as the window moves.
// A monitor-sized ImageFiltered layer would retain full-screen render targets.
class _Wallpaper extends StatefulWidget {
  const _Wallpaper({
    required this.path,
    required this.size,
    required this.tint,
  });

  final String path;
  final Size size;
  final Color tint;

  @override
  State<_Wallpaper> createState() => _WallpaperState();
}

class _WallpaperState extends State<_Wallpaper> {
  ui.Image? _blurred;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_Wallpaper oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path || oldWidget.size != widget.size) _load();
  }

  Future<void> _load() async {
    final revision = ++_revision;
    final size = widget.size;
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? source;
    ui.Image? image;
    try {
      buffer = await ui.ImmutableBuffer.fromFilePath(widget.path);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      if (!mounted || revision != _revision) return;
      final scale = math.min(
        1.0,
        math.min(128 / descriptor.width, 256 / descriptor.height),
      );
      codec = await descriptor.instantiateCodec(
        targetWidth: math.max(1, (descriptor.width * scale).round()),
        targetHeight: math.max(1, (descriptor.height * scale).round()),
      );
      source = (await codec.getNextFrame()).image;
      if (!mounted || revision != _revision) return;
      image = await _blur(source, size);
    } on Object {
      // An unreadable or replaced wallpaper falls back to the solid tint.
    } finally {
      source?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
    if (!mounted || revision != _revision) {
      image?.dispose();
      return;
    }
    final previous = _blurred;
    if (image != previous) setState(() => _blurred = image);
    previous?.dispose();
  }

  static Future<ui.Image> _blur(ui.Image source, Size monitor) async {
    final scale = 128 / monitor.longestSide;
    final width = math.max(1, (monitor.width * scale).round());
    final height = math.max(1, (monitor.height * scale).round());
    final size = Size(width.toDouble(), height.toDouble());
    final input = Size(source.width.toDouble(), source.height.toDouble());
    final fit = applyBoxFit(BoxFit.cover, input, monitor);
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawImageRect(
      source,
      Alignment.center.inscribe(fit.source, Offset.zero & input),
      Offset.zero & size,
      Paint()
        ..imageFilter = ui.ImageFilter.blur(
          sigmaX: 80 * width / monitor.width,
          sigmaY: 80 * height / monitor.height,
          tileMode: TileMode.clamp,
        ),
    );
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(width, height);
    } finally {
      picture.dispose();
    }
  }

  @override
  void dispose() {
    _blurred?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RawImage(
    image: _blurred,
    fit: BoxFit.fill,
    color: widget.tint,
    colorBlendMode: BlendMode.luminosity,
    filterQuality: FilterQuality.low,
  );
}
