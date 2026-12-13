// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:math';

import '../models/playlist_profile.dart';

enum FasterDownloadsAnswer {
  /// Every playlist allows 1 connection: it can't be turned on.
  refuse,

  /// A playlist allows 2 or more: say how many a movie can take first.
  warn,

  /// None says it allows more than 1 and some don't say at all (an M3U).
  unknown,
}

/// What turning on Faster downloads: IPTV would mean for the viewer's
/// playlists (owner, 2026-12-13: "Vesper could deny turning it on if it sees
/// 1 connection. If it see mores give the warning"). The numbers are the
/// ones Playlist Manager shows.
class FasterDownloadsCheck {
  FasterDownloadsCheck(List<PlaylistProfile> playlists)
      : _limits = [for (final p in playlists) (p.name, _limitOf(p))];

  final List<(String, int?)> _limits;

  /// 1 to 3 (a movie never takes more), null = the account never said.
  static int? _limitOf(PlaylistProfile p) => p.unlimitedConnections
      ? 3
      : p.maxConnections == null
          ? null
          : min(3, max(1, p.maxConnections!));

  /// The playlists that allow 1: their movies stay on it, switch or not.
  List<String> get oneOnly => [
        for (final (name, limit) in _limits)
          if (limit == 1) name
      ];

  FasterDownloadsAnswer get answer =>
      _limits.isNotEmpty && oneOnly.length == _limits.length
          ? FasterDownloadsAnswer.refuse
          : _limits.any((l) => (l.$2 ?? 0) > 1)
              ? FasterDownloadsAnswer.warn
              : FasterDownloadsAnswer.unknown;

  /// The most connections one movie can take: 2 or 3 (a playlist that
  /// doesn't say gets 3, see VodStallLog.readAheadPlan).
  int get most => [for (final (_, limit) in _limits) limit ?? 3].fold(1, max);
}
