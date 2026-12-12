// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'package:flutter/widgets.dart';

import '../utils/desktop_platform.dart';

/// Apple TV: away this long (the TV button, another app, the screen saver)
/// and the app opens like a launch when it comes back (main.dart
/// `_relaunchIfDue`; leaving with Menu always does). tvOS keeps apps alive,
/// so Startup > Open on never applied (owner, 2026-11-28).
const appleTvRelaunchAfter = Duration(minutes: 15);

/// Whether coming back on screen opens like a launch: Menu took the viewer
/// out (the press went to tvOS within 5 s of the app going off screen), or
/// it was away [appleTvRelaunchAfter] or more.
({bool due, bool byMenu}) appleTvRelaunchDue(
    {required DateTime hiddenAt,
    required DateTime backAt,
    DateTime? menuLeftAt}) {
  final byMenu = menuLeftAt != null &&
      hiddenAt.difference(menuLeftAt).abs() <= const Duration(seconds: 5);
  return (
    due: byMenu || backAt.difference(hiddenAt) >= appleTvRelaunchAfter,
    byMenu: byMenu
  );
}

/// Apple TV: back on screen after the TV / Home button.
///
/// media_kit's `Video` pauses its player when the app goes to the background
/// ([mediaKitPausesInBackground]: Apple TV has no background audio) and
/// never plays it again, and tvOS suspends the app, so the stream's
/// connection is gone too. Android's warm return resumes the last channel
/// (`AppExit.afterWarm`); Apple TV never takes that path (`AppExit.warm`
/// leaves it to the system), so a live channel came back as a still,
/// paused picture. The players reopen live from here (a movie stays paused
/// where it was: the viewer presses Play).
///
/// Only a real hide counts (Home screen, another app, the screen saver);
/// Control Center or Siri over the app only make it inactive.
class AppleTvComeback {
  AppleTvComeback._();

  /// Settings > Playback > Live TV > Free the connection when you leave
  /// (device-only, off; main.dart reads the setting through it). Android
  /// lets go 2 min after Home (`PlaybackService._releaseWhileHidden`,
  /// HVACMike); tvOS suspends the app within seconds, so a timer would
  /// never run: Apple TV lets go as the app is hidden ([releasesOnHide]),
  /// and coming back opens the channel at live as it always did here.
  static bool Function() freeConnectionAway = () => false;

  /// Hidden with a live channel playing: let go of its stream now? Not a
  /// movie / episode (it stays paused where it was), catch-up, a channel
  /// the viewer paused (Live pause keeps its copy) or picture in picture.
  static bool releasesOnHide({
    required bool enabled,
    required bool live,
    bool catchup = false,
    bool pausedByViewer = false,
    bool pip = false,
  }) =>
      enabled && live && !catchup && !pausedByViewer && !pip;

  /// Calls [onBack] with how long the app was hidden, each time it comes
  /// back on screen, and [onHidden] as it leaves. Null (nothing to dispose)
  /// off Apple TV. [enabled] is for tests.
  static AppLifecycleListener? listen(void Function(Duration away) onBack,
      {VoidCallback? onHidden, bool? enabled}) {
    if (!(enabled ?? isAppleTv)) return null;
    DateTime? hiddenAt;
    return AppLifecycleListener(
      onHide: () {
        if (hiddenAt != null) return;
        hiddenAt = DateTime.now();
        onHidden?.call();
      },
      onResume: () {
        final at = hiddenAt;
        hiddenAt = null;
        if (at != null) onBack(DateTime.now().difference(at));
      },
    );
  }
}
