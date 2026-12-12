// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

/// Android: back on screen after the box slept (or the Home button, another
/// app) with a live channel open.
///
/// The player pauses when the app leaves the screen and plays again from the
/// same spot when it comes back (video_player's own lifecycle observer). After
/// a long time that is a stream from hours ago whose connection the provider
/// closed long before: the picture stayed frozen on the paused frame until
/// the viewer zapped (Discord, LOG-8WJJ7Q, onn 4K Pro: paused from 14:47 or
/// earlier, back at 18:11, nothing reopened it). Away [after] or more, the
/// channel is reloaded at live instead (`PlaybackService.comeBack`). A short
/// absence carries on as before (the viewer's report: a brief sleep was fine).
///
/// The paused player still held the provider's connection while the app was
/// away: ExoPlayer keeps its socket open once its buffer is full, and Live
/// pause & rewind's copy kept downloading. HVACMike (Discord, onn 4K Pro,
/// 2026-12-11) left with the remote's Home button, and another app's
/// Multiview then said "too many connections" for 5-15 min. So [after]
/// away with the player still paused, the player is let go
/// (`PlaybackService` `_releaseWhileHidden`): the stream's connection
/// closes, and coming back plays the channel again at live, which a return
/// after [after] did anyway. A player still playing then (phone
/// picture-in-picture, background sound) is kept.
class LiveComeback {
  LiveComeback._();

  static const after = Duration(minutes: 2);

  /// Whether coming back after [away] reloads the open channel: a live
  /// channel was playing when the app left (not paused by the viewer, not
  /// catch-up), and the same live channel is still open.
  static bool reloads({
    required Duration away,
    required bool playedLive,
    required bool sameChannel,
  }) =>
      playedLive && sameChannel && away >= after;

  /// Whether the player is let go [after] away: the live channel that played
  /// when the app left is still open and its player no longer plays (paused
  /// by video_player when the app left the screen).
  static bool letsGo({
    required bool playedLive,
    required bool sameChannel,
    required bool stillPlaying,
  }) =>
      playedLive && sameChannel && !stillPlaying;

  /// "3 h 24 min", "5 min", "40 s" for the Send-log line.
  static String awayLabel(Duration away) {
    if (away.inMinutes < 1) return '${away.inSeconds} s';
    if (away.inHours < 1) return '${away.inMinutes} min';
    final m = away.inMinutes % 60;
    return m == 0 ? '${away.inHours} h' : '${away.inHours} h $m min';
  }
}
