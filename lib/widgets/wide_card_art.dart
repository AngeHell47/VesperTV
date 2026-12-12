// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../utils/image_urls.dart';
import 'hd_network_image.dart';
import 'poster_card.dart';

/// The pictures a Media Hub card shows once it turns wide (the backdrop and
/// the title logo), loaded while the remote rests on its poster.
///
/// The card used to widen first and only then download them: on a Fire
/// Stick it grew as an empty box for about 0.3 s, the logo popped in, then
/// the picture faded in (LOG-Y7F953 video, 2026-12-04). The Media Hub tab
/// and collection pages start this [warmAfter] into the rest (fast scrolling
/// asks nothing) and widen the card once [ready] says the backdrop is in:
/// it opens with its picture already drawn. A backdrop that can't load keeps
/// the poster.
class WideCardArt {
  WideCardArt.load(
    BuildContext context, {
    required String backdrop,
    String? logo,
    double? width,
  }) {
    width ??= PosterCard.wideCardWidth;
    _backdrop = _hold(context, backdrop, ImageKind.backdrop,
        PosterCard.wideArtDecodeWidth(context, width));
    final logoUrl = logo;
    _logo = logoUrl == null || logoUrl.isEmpty
        ? null
        : _hold(context, logoUrl, ImageKind.poster,
            PosterCard.wideLogoDecodeWidth(context, width));
    ready = _whenReady();
    unawaited(ready.then((ok) => _result = ok));
  }

  /// How long the remote rests on a card before its pictures are asked for.
  static const warmAfter = Duration(milliseconds: 300);

  /// Longest wait for the title logo once the backdrop is in: a slow or
  /// missing logo never holds the card back for long.
  static const logoGrace = Duration(seconds: 1);

  /// Tests: stands in for the download of one picture (true = loaded). The
  /// suite's config makes every picture load at once.
  @visibleForTesting
  static Future<bool> Function(String url)? debugLoad;

  late final _Hold _backdrop;
  _Hold? _logo;

  /// True once the backdrop is in memory (the logo too, or it took longer
  /// than [logoGrace]); false when the backdrop can't load or [release] came
  /// first.
  late final Future<bool> ready;
  bool? _result;

  /// [ready]'s answer, or null while it is still loading.
  bool? get result => _result;

  Future<bool> _whenReady() async {
    if (!await _backdrop.loaded) return false;
    final logo = _logo;
    if (logo != null) {
      await logo.loaded.timeout(logoGrace, onTimeout: () => false);
    }
    return !_released;
  }

  bool _released = false;

  /// Another card took the focus or the page left: the image cache may drop
  /// the pictures again.
  void release() {
    _released = true;
    _backdrop.release();
    _logo?.release();
  }

  static _Hold _hold(
      BuildContext context, String url, ImageKind kind, int decodeWidth) {
    final fake = debugLoad;
    if (fake != null) return _Hold(fake(url), null);
    final hold = HdImageHold.load(context,
        url: url, kind: kind, decodeWidth: decodeWidth);
    return _Hold(hold.loaded, hold);
  }
}

class _Hold {
  _Hold(this.loaded, this.hold);
  final Future<bool> loaded;
  final HdImageHold? hold;
  void release() => hold?.release();
}
