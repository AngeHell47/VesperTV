// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// A picture size for media_kit's `VideoController.setSize`.
typedef DrawSize = ({int width, int height});

/// The size a picture of [width]x[height] is drawn at on a
/// [screenWidth]x[screenHeight] screen: null = its own size (it fits), else
/// the largest size of the same shape inside the screen.
DrawSize? linuxDrawSize(
    int width, int height, int screenWidth, int screenHeight) {
  if (width <= 0 || height <= 0 || screenWidth <= 0 || screenHeight <= 0) {
    return null;
  }
  if (width <= screenWidth && height <= screenHeight) return null;
  final scale = math.min(screenWidth / width, screenHeight / height);
  final w = (width * scale).round().clamp(1, screenWidth);
  final h = (height * scale).round().clamp(1, screenHeight);
  return (width: w, height: h);
}

/// One player's choice: [fixed] = the size media_kit was told (null = the
/// picture's own size).
class LinuxRenderSizer {
  DrawSize? _fixed;
  DrawSize? get fixed => _fixed;

  /// media_kit made the picture [width]x[height]: true when it's bigger than
  /// the screen and [fixed] (now the screen-sized picture) must be set.
  /// The texture's own size is the test, not the stream's: Software video
  /// (or a GPU path that fell back to it) is already at most 1920x1080 and
  /// stays as it is on a 1080p or bigger screen.
  bool onTexture(int width, int height, int screenWidth, int screenHeight) {
    if (_fixed != null) return false;
    final want = linuxDrawSize(width, height, screenWidth, screenHeight);
    if (want == null) return false;
    _fixed = want;
    return true;
  }

  /// A stream of [width]x[height] (its own size) plays: with a size set, true
  /// when [fixed] changed (another shape, or null = it fits the screen and
  /// gets its own size back).
  bool onVideo(int width, int height, int screenWidth, int screenHeight) {
    final current = _fixed;
    if (current == null) return false;
    final want = linuxDrawSize(width, height, screenWidth, screenHeight);
    if (want == current) return false;
    _fixed = want;
    return true;
  }
}

/// Linux (GitHub #30, LOG-NAU9M7): media_kit_video makes the video texture
/// the stream's own size, so a 4K channel was drawn at 3840x2160 on every
/// frame (`VideoOutput.Resize ... 3840x2160`) on a 1280x720 / 2560x1440
/// screen. mpv dropped 9 % (small window) to 75 % (maximized, Wayland) of
/// its 50 fps frames after decoding them (decoder drops 0) while handing
/// them to the window. A picture bigger than the screen is now drawn at the
/// screen's size (mpv scales it down), never more pixels than can be shown;
/// a later stream that fits gets its own size again. Send log: `RenderSize:`.
class LinuxRenderSize {
  LinuxRenderSize._();

  static bool _unsupported = false;

  static (int, int)? _screen() {
    try {
      final view = WidgetsBinding.instance.platformDispatcher.views.first;
      final size = view.display.size;
      final w = size.width.round();
      final h = size.height.round();
      if (w <= 0 || h <= 0) return null;
      return (w, h);
    } catch (_) {
      return null;
    }
  }

  /// Watches [player]'s picture for as long as it lives (Linux only).
  static void attach(Player player, VideoController controller, String tag) {
    if (!Platform.isLinux || _unsupported) return;
    final sizer = LinuxRenderSizer();

    Future<void> apply(String why) async {
      final size = sizer.fixed;
      try {
        if (size == null) {
          await controller.setSize();
        } else {
          await controller.setSize(width: size.width, height: size.height);
        }
        final drawn =
            size == null ? 'its own size' : '${size.width}x${size.height}';
        debugPrint('RenderSize: "$tag" $why: drawn at $drawn');
      } catch (e) {
        if (e is MissingPluginException || e is UnimplementedError) {
          _unsupported = true;
        }
        debugPrint('RenderSize: "$tag" setSize failed: $e');
      }
    }

    void onRect() {
      if (_unsupported) return;
      final rect = controller.rect.value;
      final screen = _screen();
      if (rect == null || screen == null) return;
      final w = rect.width.round();
      final h = rect.height.round();
      if (!sizer.onTexture(w, h, screen.$1, screen.$2)) return;
      unawaited(
          apply('${w}x$h picture on a ${screen.$1}x${screen.$2} screen'));
    }

    controller.rect.addListener(onRect);
    player.stream.videoParams.listen((params) {
      if (_unsupported) return;
      final dw = params.dw;
      final dh = params.dh;
      if (dw == null || dh == null || dw <= 0 || dh <= 0) return;
      final rotate = params.rotate ?? 0;
      final turned = rotate == 90 || rotate == 270;
      final w = turned ? dh : dw;
      final h = turned ? dw : dh;
      final screen = _screen();
      if (screen == null) return;
      if (!sizer.onVideo(w, h, screen.$1, screen.$2)) return;
      unawaited(
          apply('${w}x$h stream on a ${screen.$1}x${screen.$2} screen'));
    }, onDone: () {
      try {
        controller.rect.removeListener(onRect);
      } catch (_) {}
    });
  }
}
