// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'user_activity.dart';

/// Whether someone is using VesperTV while it is on screen, for the
/// content update job (`ContentUpdates`): on screen and not in use, the
/// playlists due soon update behind the UI instead of asking "Update
/// content now?" at the next launch (owner, 2026-12-10: his box keeps
/// VesperTV on screen all day, and the hourly job left at once each time it
/// was on screen; he picked "Playing = in use").
///
/// In use = any of: something open in the player (playing or paused: the
/// main player, the guide preview / mini player), Multiview open, V-Musik
/// playing, a recording or download running, a remote key / touch / mouse
/// in the last [inputWindow] ([UserActivity]).
class BoxInUse {
  BoxInUse._();

  /// No key, touch or mouse for this long = nobody at the box.
  static const inputWindow = Duration(minutes: 30);

  /// Multiview screens open now (Android's `MultiviewScreen`, and
  /// `DesktopMultiviewScreen` on computers / iPhone / Apple TV).
  static int multiviewOpen = 0;

  /// mpv full-screen players open now (`DesktopPlayerScreen`: computers,
  /// iPhone, Apple TV), playing or paused.
  static int playerScreens = 0;

  /// Why the box is in use, or null when it isn't. Pure: the live checks
  /// are passed in ([current] reads them).
  static String? reasonOf({
    required bool player,
    required bool multiview,
    required bool music,
    required bool recording,
    required DateTime? lastInput,
    required DateTime now,
  }) {
    if (player) return 'player';
    if (multiview) return 'multiview';
    if (music) return 'music';
    if (recording) return 'recording';
    if (lastInput != null && now.difference(lastInput) < inputWindow) {
      return 'remote ${now.difference(lastInput).inMinutes} min ago';
    }
    return null;
  }

  /// The live state, wired by main.dart (the player, V-Musik and the
  /// recordings live there); null = nothing wired (tests, headless).
  static bool Function()? playerOpen;
  static bool Function()? musicPlaying;
  static bool Function()? recordingNow;

  /// Why the box is in use right now, or null.
  static String? current([DateTime? now]) => reasonOf(
        player: (playerOpen?.call() ?? false) || playerScreens > 0,
        multiview: multiviewOpen > 0,
        music: musicPlaying?.call() ?? false,
        recording: recordingNow?.call() ?? false,
        lastInput: UserActivity.lastInput,
        now: now ?? DateTime.now(),
      );
}
