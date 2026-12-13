// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'package:flutter/foundation.dart';

import '../l10n/l10n.dart';
import '../models/channel.dart';
import '../widgets/top_notice_overlay.dart';

/// A live channel whose provider plays the same seconds over and over
/// (Reddit, LOG-8LZTYN, Fire TV Cube: "plays bout 7 seconds skips back n
/// plays same part again over n over"): the picture stands still at every
/// seam, the freeze guard starts it again, and nothing told the viewer in
/// 500 of those. Nothing here can stop the loop; this notices it, says so
/// once, and spaces out the restarts that open a new provider connection.
///
/// A loop = [freezes] freezes within [window], about evenly spaced (the
/// longest wait between two at most half as long again as the shortest;
/// 14-20 s in that log). Freezes here and there are something else: not
/// the provider's to blame.
class LiveLoopWatch {
  LiveLoopWatch({
    this.freezes = 4,
    this.window = const Duration(minutes: 2),
    this.shortestStep = const Duration(seconds: 10),
    this.waits = const [30, 60],
  });

  final int freezes;
  final Duration window;

  /// Freezes closer together than this are a box that freezes again right
  /// after every restart (even steps too, 5-8 s): ours, not the provider's.
  final Duration shortestStep;

  /// Seconds between two reconnecting restarts once it loops.
  final List<int> waits;

  String? _channel;
  final List<DateTime> _at = [];
  bool _told = false;
  bool _looping = false;
  int _restarts = 0;
  DateTime? _lastRestart;

  bool get looping => _looping;

  void _forget() {
    _at.clear();
    _looping = false;
    _restarts = 0;
    _lastRestart = null;
  }

  /// The picture of [channel] froze (once per freeze). True = it loops and
  /// the viewer hasn't been told yet: say it now. Another channel starts
  /// over; so does one that played [window] without a freeze (told stays).
  bool froze(String channel, DateTime now) {
    if (channel != _channel) {
      _channel = channel;
      _told = false;
      _forget();
    }
    // Since the picture was started again, not since it froze: a long wait
    // isn't two minutes of clean play.
    final restarted = _lastRestart;
    final from = _at.isEmpty
        ? null
        : restarted != null && restarted.isAfter(_at.last)
            ? restarted
            : _at.last;
    if (from != null && now.difference(from) > window) _forget();
    _at.add(now);
    if (_at.length > freezes) _at.removeAt(0);
    if (!_looping && _evenlySpaced()) {
      _looping = true;
      debugPrint('LiveLoop: $freezes freezes in '
          '${_at.last.difference(_at.first).inSeconds} s at even steps: the '
          'provider plays the same part again');
    }
    if (!_looping || _told) return false;
    return _told = true;
  }

  bool _evenlySpaced() {
    if (_at.length < freezes || _at.last.difference(_at.first) > window) {
      return false;
    }
    var shortest = window;
    var longest = Duration.zero;
    for (var i = 1; i < _at.length; i++) {
      final step = _at[i].difference(_at[i - 1]);
      if (step < shortest) shortest = step;
      if (step > longest) longest = step;
    }
    return shortest >= shortestStep &&
        longest.inMilliseconds <= shortest.inMilliseconds * 1.5;
  }

  /// Whether a restart that opens a new provider connection may go now;
  /// true counts it.
  bool mayReconnect(DateTime now) {
    final last = _lastRestart;
    if (_looping && last != null) {
      final wait = waits[_restarts.clamp(0, waits.length - 1)];
      if (now.difference(last).inSeconds < wait) return false;
    }
    _lastRestart = now;
    if (_looping) _restarts++;
    return true;
  }

  /// Whether the Sources list has another stream for a channel
  /// (PlaybackService sets it).
  static Future<bool> Function(Channel channel) hasOtherSource =
      (_) async => false;

  /// The message, once per channel ([froze]).
  static Future<void> tellViewer(Channel channel) async {
    var other = false;
    try {
      other = await hasOtherSource(channel).timeout(const Duration(seconds: 5));
    } catch (_) {
      // Not known: no hint at Sources.
    }
    debugPrint('LiveLoop: told the viewer (another source: $other)');
    TopNotice.show(
        other
            ? tr(
                'This channel keeps starting over at your provider. Try another source.')
            : tr('This channel keeps starting over at your provider.'),
        duration: const Duration(seconds: 10));
  }
}
