// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'package:flutter/material.dart';

import '../models/channel.dart';

/// Over the black while AetherEngine opens a stream mpv was playing (a DV /
/// HDR channel taken from the preview, or one that turned out HDR): the
/// channel's logo and a spinner (owner's "2", 2026-12-12). The preview's
/// own last frame isn't used: on Apple TV it is on mpv's native plane (no
/// Flutter texture to keep), and mpv's screenshot of an HDR frame comes out
/// without tone mapping (washed out) while it holds the one connection.
class EngineSwitchCover extends StatelessWidget {
  const EngineSwitchCover({super.key, required this.channel});

  final Channel channel;

  @override
  Widget build(BuildContext context) {
    final logo = channel.logoUrl;
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (logo != null && logo.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 20),
                child: SizedBox(
                  width: 160,
                  height: 90,
                  child: Image.network(logo,
                      fit: BoxFit.contain,
                      cacheWidth: 320,
                      errorBuilder: (_, __, ___) => const SizedBox.shrink()),
                ),
              ),
            const SizedBox(
              width: 36,
              height: 36,
              child: CircularProgressIndicator(
                  strokeWidth: 3, color: Colors.white70),
            ),
          ],
        ),
      ),
    );
  }
}
