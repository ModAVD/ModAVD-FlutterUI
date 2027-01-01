import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import '../../domain/values.dart';
import 'state/classic_apps_store.dart';
import 'state/classic_tokens.dart';

/// App icon (`app-ic` in `app.css` / `apps.js`): 28% rounded image cached from
/// `/api/app-icons/{hash}`, or letter glyph fallback on `--well-2`.
class ClassicAppIcon extends StatefulWidget {
  const ClassicAppIcon({
    super.key,
    required this.app,
    required this.apps,
    this.size = 30,
    this.fontSize,
  });

  final Json app;
  final ClassicAppsStore apps;
  final double size;
  final double? fontSize;

  @override
  State<ClassicAppIcon> createState() => _ClassicAppIconState();
}

class _ClassicAppIconState extends State<ClassicAppIcon> {
  Uint8List? _bytes;
  String _loadedHash = '';

  void _syncIcon({bool reset = false}) {
    final hash = val(widget.app['icon']);
    if (!reset && hash == _loadedHash) return;
    _loadedHash = hash;
    _bytes = null;
    if (hash.isEmpty) return;
    final apps = widget.apps;
    apps.getIconBytes(hash).then((bytes) {
      if (!mounted || apps != widget.apps || hash != _loadedHash) return;
      if (bytes != null) {
        setState(() => _bytes = bytes);
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _syncIcon();
  }

  @override
  void didUpdateWidget(ClassicAppIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncIcon(reset: widget.apps != oldWidget.apps);
  }

  @override
  Widget build(BuildContext context) {
    final t = ClassicTokensScope.of(context);
    final radius = BorderRadius.circular(widget.size * 0.28);

    if (_bytes != null) {
      final edge = (widget.size * MediaQuery.devicePixelRatioOf(context))
          .ceil();
      return ClipRRect(
        borderRadius: radius,
        child: Image(
          image: ResizeImage(
            MemoryImage(_bytes!),
            width: edge,
            height: edge,
            policy: ResizeImagePolicy.fit,
          ),
          width: widget.size,
          height: widget.size,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => _letterBox(t, radius),
        ),
      );
    }
    return _letterBox(t, radius);
  }

  Widget _letterBox(ClassicTokens t, BorderRadius radius) {
    return Container(
      width: widget.size,
      height: widget.size,
      decoration: BoxDecoration(
        color: t.well2,
        borderRadius: radius,
        border: t.highContrast ? Border.all(color: t.line2) : null,
      ),
      alignment: Alignment.center,
      child: Text(
        ClassicAppsStore.letterFor(widget.app),
        style: t.textStyle(
          size: widget.fontSize ?? widget.size * 0.45,
          weight: FontWeight.w600,
          color: t.ink2,
          height: widget.fontSize == null ? null : 1.0,
        ),
      ),
    );
  }
}
