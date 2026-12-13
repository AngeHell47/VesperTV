// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/l10n/l10n.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/services/live_freeze_guard.dart';
import 'package:nox_iptv/services/live_loop_watch.dart';
import 'package:nox_iptv/widgets/top_notice_overlay.dart';

/// A live channel that starts over at the provider (Reddit, LOG-8LZTYN: the
/// same seconds for hours, the picture still at every seam, 503 restarts
/// and not a word to the viewer).
void main() {
  late int frames;
  late String key;
  late String channel;
  late bool reconnects;
  late List<String> actions;
  late DateTime now;
  late LiveFreezeGuard guard;

  setUp(() {
    frames = 0;
    key = 'p1|ch1';
    channel = 'ch1';
    reconnects = false;
    actions = [];
    now = DateTime(2026, 12, 13, 9);
    guard = LiveFreezeGuard(
      target: () => (
        player: Object(),
        key: key,
        channel: channel,
        playing: true,
        buffering: false
      ),
      stats: (_) async =>
          {'rendered': frames, 'height': 720, 'bufferedMs': 15000},
      nudge: () async => actions.add('nudge'),
      reload: () async => actions.add('reload'),
      onLoop: () => actions.add('told'),
      nudgeReconnects: () => reconnects,
      clock: () => now,
    );
  });

  Future<void> second({bool moving = false}) async {
    now = now.add(const Duration(seconds: 1));
    if (moving) frames += 25;
    await guard.tick();
  }

  Iterable<String> restarts() => actions.where((a) => a != 'told');

  /// Plays [seconds], then the picture stands still until a restart.
  /// Returns the seconds it stood still.
  Future<int> turn(int seconds) async {
    for (var i = 0; i < seconds; i++) {
      await second(moving: true);
    }
    final before = restarts().length;
    for (var i = 1; i <= 200; i++) {
      await second();
      if (restarts().length > before) return i;
    }
    fail('never restarted');
  }

  test(
      'told once, at the 4th even freeze; from the own copy every restart '
      'still comes at once', () async {
    for (var i = 0; i < 3; i++) {
      await turn(16);
    }
    expect(actions, ['nudge', 'nudge', 'nudge']);
    await turn(16);
    expect(actions.sublist(3), ['told', 'nudge']);
    for (var i = 0; i < 30; i++) {
      expect(await turn(14 + i % 4), 3);
    }
    expect(actions.where((a) => a == 'told'), hasLength(1));
    expect(actions, isNot(contains('reload')));
  });

  test('restarts that open a new connection wait longer and longer', () async {
    reconnects = true;
    for (var i = 0; i < 3; i++) {
      expect(await turn(16), 3);
    }
    final gaps = [for (var i = 0; i < 6; i++) 14 + await turn(14)];
    expect(gaps, [30, 60, 60, 60, 60, 60]);
    // The loop ended (two minutes without a freeze): at once again.
    for (var i = 0; i < 125; i++) {
      await second(moving: true);
    }
    expect(await turn(1), 3);
    expect(actions.where((a) => a == 'told'), hasLength(1));
  });

  test('a reload (a new player) goes on counting, another channel starts over',
      () async {
    await turn(16);
    await turn(16);
    key = 'p2|ch1';
    await turn(16);
    await turn(16);
    expect(actions, contains('told'));
    channel = 'ch2';
    key = 'p2|ch2';
    actions.clear();
    for (var i = 0; i < 3; i++) {
      await turn(16);
    }
    expect(actions, isNot(contains('told')));
    await turn(16);
    expect(actions, contains('told'));
  });

  test('freezes here and there are not called a loop', () async {
    for (final s in [5, 40, 12, 30, 6, 25, 60, 9]) {
      await turn(s);
    }
    expect(actions, isNot(contains('told')));
  });

  test('a box that freezes again right after every restart: not the provider',
      () async {
    for (var i = 0; i < 20; i++) {
      await turn(3 + i % 2);
    }
    expect(actions, isNot(contains('told')));
    expect(guard.loop.looping, isFalse);
  });

  test("the log's own freezes: told once, in the loop's first minute", () {
    final watch = LiveLoopWatch();
    // Seconds after the first freeze (151 s of still picture after it).
    const log = [
      0, 167, 186, 205, 225, 245, 265, 283, 302, 321, 340, 359, //
      378, 397, 414, 432, 451, 469, 487, 505, 518, 533, 551, 569
    ];
    expect([
      for (final s in log)
        if (watch.froze('c', now.add(Duration(seconds: s)))) s
    ], [
      225
    ]);
  });

  test('the message points at Sources only when there is another one',
      () async {
    await L10n.apply('en');
    final before = LiveLoopWatch.hasOtherSource;
    addTearDown(() => LiveLoopWatch.hasOtherSource = before);
    final ch = Channel(
        id: 'p::1',
        rawId: '1',
        playlistId: 'p',
        name: 'A',
        group: 'G',
        url: 'http://host/1.ts');
    LiveLoopWatch.hasOtherSource = (_) async => true;
    await LiveLoopWatch.tellViewer(ch);
    expect(TopNotice.current.value?.text,
        'This channel keeps starting over at your provider. Try another source.');
    for (final no in <Future<bool> Function(Channel)>[
      (_) async => false,
      (_) async => throw StateError('server'),
    ]) {
      LiveLoopWatch.hasOtherSource = no;
      await LiveLoopWatch.tellViewer(ch);
      expect(TopNotice.current.value?.text,
          'This channel keeps starting over at your provider.');
    }
    for (final l in ['fr', 'es', 'it', 'de', 'el', 'pl', 'uk', 'pt']) {
      await L10n.apply(l);
      for (final s in [
        'This channel keeps starting over at your provider.',
        'This channel keeps starting over at your provider. Try another source.',
      ]) {
        expect(tr(s), isNot(s), reason: l);
      }
    }
    await L10n.apply('en');
  });
}
