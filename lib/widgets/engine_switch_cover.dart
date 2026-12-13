// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../models/channel.dart';
import '../utils/video_fit.dart';
import 'fitted_picture_box.dart';

/// What shows while AetherEngine opens a stream mpv was playing (a DV / HDR
/// channel taken from the preview, or one that turned out HDR), until its
/// first picture: the picture mpv showed last, frozen, like Android's zap
/// cover (owner, 1278: "the picture didn't freeze it shows the logo"), with
/// one small spinner in the middle (1278 showed two: this one and the
/// player's buffering spinner, which now waits while this is up).
///
/// - [heldOnPlane]: Apple TV, mpv's native plane keeps its last frame
///   (AppleTvVideoPlane.holdLastPicture): this draws nothing but the spinner,
///   so the plane shows through AetherVideo's hole (HDR included).
/// - [frozen]: mpv's texture picture captured before it went (iPhone, or an
///   Apple TV player off the plane), sized by [fit] like the player sizes
///   its picture ([VideoFit.sizeIn]), the screen's edge cropping what
///   spills: no jump to AetherEngine's picture in Crop or a zoom.
/// - Neither (no picture to keep, a zap inside AetherEngine): the channel's
///   logo over black.
class EngineSwitchCover extends StatelessWidget {
  const EngineSwitchCover(
      {super.key,
      required this.channel,
      this.frozen,
      this.heldOnPlane = false,
      this.fit = VideoFit.fit});

  final Channel channel;
  final ui.Image? frozen;
  final bool heldOnPlane;
  final VideoFit fit;

  static const spinnerKey = ValueKey('engine-switch-spinner');
  static const logoKey = ValueKey('engine-switch-logo');
  static const frozenKey = ValueKey('engine-switch-frozen');

  @override
  Widget build(BuildContext context) {
    const spinner = Center(
      child: SizedBox(
        key: spinnerKey,
        width: 36,
        height: 36,
        child: CircularProgressIndicator(strokeWidth: 3, color: Colors.white70),
      ),
    );
    if (heldOnPlane) return const IgnorePointer(child: spinner);
    final picture = frozen;
    if (picture != null) {
      return IgnorePointer(
        child: ColoredBox(
          color: Colors.black,
          child: Stack(fit: StackFit.expand, children: [
            ClipRect(
              child: LayoutBuilder(builder: (context, c) {
                final pane = c.biggest;
                final ratio = picture.width / picture.height;
                final known = pane.width.isFinite &&
                    pane.height.isFinite &&
                    pane.height > 0 &&
                    ratio.isFinite &&
                    ratio > 0;
                return FittedPictureBox(
                  size: known ? fit.sizeIn(pane, ratio) : pane,
                  child: RawImage(
                      key: frozenKey,
                      image: picture,
                      fit: known ? BoxFit.fill : BoxFit.contain),
                );
              }),
            ),
            spinner,
          ]),
        ),
      );
    }
    final logo = channel.logoUrl;
    return IgnorePointer(
      child: ColoredBox(
        color: Colors.black,
        child: Stack(fit: StackFit.expand, children: [
          if (logo != null && logo.isNotEmpty)
            // Above the spinner, which stays in the middle like every
            // other spinner of the player.
            Align(
              alignment: const Alignment(0, -0.32),
              child: SizedBox(
                key: logoKey,
                width: 160,
                height: 90,
                child: Image.network(logo,
                    fit: BoxFit.contain,
                    cacheWidth: 320,
                    errorBuilder: (_, __, ___) => const SizedBox.shrink()),
              ),
            ),
          spinner,
        ]),
      ),
    );
  }
}
