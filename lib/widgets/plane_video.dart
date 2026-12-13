// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';

import '../services/apple_tv_video_plane.dart';
import 'radio_screen.dart';
import '../utils/video_fit.dart';

/// Where the guide's player shows on Apple TV (full screen, the guide's
/// preview, Home's and Sports Trak's mini players): asks for the native
/// video plane for [player] and, once mpv draws there, leaves a clear hole
/// the plane shows through ([AppleTvVideoPlane]). Until then, and wherever
/// the plane can't be used (not Apple TV, a failed start), [child] (the
/// texture `Video`) shows as before.
class PlaneVideo extends StatefulWidget {
  const PlaneVideo({
    super.key,
    required this.player,
    required this.child,
    this.fit,
    this.ratio,
    this.radius = 0,
    this.why = 'preview',
  });

  final Player player;
  final Widget child;

  /// Full screen's picture mode; null = fitted (every preview).
  final VideoFit? fit;

  /// The picture's shape (media_kit's video rect), for [fit].
  final double? Function()? ratio;

  /// The plane's corner radius (window points).
  final double radius;

  /// For Send log: which place.
  final String why;

  @override
  State<PlaneVideo> createState() => PlaneVideoState();
}

class PlaneVideoState extends State<PlaneVideo> {
  final _key = GlobalKey();
  final _textureKey = GlobalKey();

  static final List<PlaneVideoState> _shown = [];

  /// The texture picture [player] shows now (iPhone, or an Apple TV player
  /// off the plane), as an image at most [maxWidth] wide: what stays on
  /// screen while AetherEngine opens the stream mpv let go of
  /// (EngineSwitchCover). Null when no place paints its texture (the plane
  /// shows it, a page covers it), or the capture failed / came out empty
  /// ([pictureLooksBlank]). Taken before mpv goes: its texture leaves with it.
  static Future<ui.Image?> captureTexture(Player player,
      {double maxWidth = 1280}) async {
    for (final place in _shown.reversed) {
      if (!identical(place.player, player) || !place.visible) continue;
      if (identical(AppleTvVideoPlane.showing.value, player)) return null;
      final boundary = place._textureKey.currentContext?.findRenderObject();
      if (boundary is! RenderRepaintBoundary ||
          !boundary.attached ||
          !boundary.hasSize ||
          boundary.size.isEmpty) {
        continue;
      }
      try {
        final ratio = (maxWidth / boundary.size.width).clamp(0.25, 2.0);
        final image = await boundary.toImage(pixelRatio: ratio);
        if (await pictureLooksBlank(image)) {
          image.dispose();
          debugPrint('EngineSwitch: the texture picture came out blank');
          return null;
        }
        return image;
      } catch (e) {
        debugPrint('EngineSwitch: no texture picture ($e)');
        return null;
      }
    }
    return null;
  }

  bool _tickerOn = true;
  bool _registered = false;

  Player get player => widget.player;
  VideoFit? get fit => widget.fit;
  double? Function()? get ratio => widget.ratio;
  double get radius => widget.radius;
  String get why => widget.why;

  RenderBox? get box => _key.currentContext?.findRenderObject() as RenderBox?;

  /// Painted this frame (a route covered by an opaque one has its tickers
  /// off, like a hidden Visibility).
  bool get visible => mounted && _tickerOn;

  @override
  void initState() {
    super.initState();
    _shown.add(this);
    if (AppleTvVideoPlane.available) {
      _registered = true;
      AppleTvVideoPlane.registerHole(this);
      _want();
    }
  }

  @override
  void didUpdateWidget(PlaneVideo oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.player, widget.player)) _want();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tickerOn = TickerMode.valuesOf(context).enabled;
    if (_registered) SchedulerBinding.instance.scheduleFrame();
  }

  void _want() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) AppleTvVideoPlane.want(widget.player, why: widget.why);
    });
  }

  @override
  void dispose() {
    _shown.remove(this);
    if (_registered) AppleTvVideoPlane.unregisterHole(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
        fit: StackFit.passthrough,
        children: [
          _picture(),
          // Radio channels (sound, no video track): logo, name and guide
          // instead of the last picture of the channel before.
          Positioned.fill(
              child: DesktopRadioLayer(
                  player: widget.player, full: widget.fit != null)),
        ],
      );

  Widget _picture() {
    // Its own layer, for [captureTexture].
    final texture = RepaintBoundary(key: _textureKey, child: widget.child);
    if (!_registered) return texture;
    return ValueListenableBuilder<Player?>(
      valueListenable: AppleTvVideoPlane.showing,
      builder: (context, showing, _) {
        final on = identical(showing, widget.player);
        return Stack(
          fit: StackFit.expand,
          children: [
            Offstage(offstage: on, child: texture),
            // Own repaint boundary: the clear must be its own small picture,
            // drawn onto the frame after what's behind it (inside a bigger
            // cached picture it would only clear that picture's pixels).
            if (on) RepaintBoundary(child: _PlaneHole(key: _key)),
          ],
        );
      },
    );
  }
}

class _PlaneHole extends LeafRenderObjectWidget {
  const _PlaneHole({super.key});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderPlaneHole();
}

class _RenderPlaneHole extends RenderBox {
  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void paint(PaintingContext context, Offset offset) {
    context.canvas
        .drawRect(offset & size, Paint()..blendMode = BlendMode.clear);
  }
}

/// A captured picture with (almost) one colour (a texture the capture
/// didn't reach comes out black or clear): the logo instead.
@visibleForTesting
Future<bool> pictureLooksBlank(ui.Image image) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  if (data == null || data.lengthInBytes < 4) return true;
  final pixels = data.lengthInBytes ~/ 4;
  final step = (pixels / 2000).ceil().clamp(1, pixels);
  var lo = 255 * 3, hi = 0, opaque = 0, seen = 0;
  for (var i = 0; i < pixels; i += step) {
    final o = i * 4;
    final a = data.getUint8(o + 3);
    seen++;
    if (a < 16) continue;
    opaque++;
    final sum = data.getUint8(o) + data.getUint8(o + 1) + data.getUint8(o + 2);
    if (sum < lo) lo = sum;
    if (sum > hi) hi = sum;
  }
  if (opaque < seen ~/ 2) return true;
  return hi - lo < 24;
}
