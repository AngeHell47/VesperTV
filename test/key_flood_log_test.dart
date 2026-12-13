// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/services/key_flood_log.dart';

/// Send log's KeyFlood lines: an arrow that keeps coming.
void main() {
  late List<String> lines;
  late KeyFloodLog log;
  late DateTime now;

  setUp(() {
    lines = [];
    now = DateTime(2026, 12, 13);
    log = KeyFloodLog(
        log: lines.add, device: () async => '"Remote"', now: () => now);
  });

  Future<void> wait(WidgetTester t, int ms) async {
    now = now.add(Duration(milliseconds: ms));
    await t.pump(Duration(milliseconds: ms));
  }

  const left = LogicalKeyboardKey.arrowLeft;
  const down = LogicalKeyboardKey.arrowDown;
  final physical = {
    left: PhysicalKeyboardKey.arrowLeft,
    down: PhysicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowRight: PhysicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.select: PhysicalKeyboardKey.select,
  };

  void press(LogicalKeyboardKey k) => expect(
      log.handle(KeyDownEvent(
          physicalKey: physical[k]!, logicalKey: k, timeStamp: Duration.zero)),
      isFalse);
  void repeat(LogicalKeyboardKey k) => expect(
      log.handle(KeyRepeatEvent(
          physicalKey: physical[k]!, logicalKey: k, timeStamp: Duration.zero)),
      isFalse);
  void up(LogicalKeyboardKey k) => expect(
      log.handle(KeyUpEvent(
          physicalKey: physical[k]!, logicalKey: k, timeStamp: Duration.zero)),
      isFalse);

  Future<void> hold(WidgetTester t, LogicalKeyboardKey k, int ms,
      {bool release = true}) async {
    press(k);
    for (var at = 400; at <= ms; at += 50) {
      await wait(t, at == 400 ? 400 : 50);
      repeat(k);
    }
    if (release) up(k);
  }

  testWidgets('Left repeating: a line when it starts, one when it ends',
      (t) async {
    await hold(t, left, 8000);
    await wait(t, 200);
    expect(lines, hasLength(2));
    expect(
        lines.first,
        'KeyFlood: Left keeps coming for 5.0 s: 93 repeats, 1 new presses, '
        'VesperTV keyboard closed, Remote assistance off, from "Remote"');
    expect(lines.last,
        'KeyFlood: Left ended after 8.0 s (let go): 153 repeats, 1 new presses');
  });

  testWidgets('its release never comes', (t) async {
    await hold(t, left, 6000, release: false);
    await wait(t, 1600);
    expect(lines.last, contains('(no release came)'));
  });

  testWidgets('a stream of new presses counts too', (t) async {
    for (var i = 0; i < 70; i++) {
      press(left);
      await wait(t, 20);
      up(left);
      await wait(t, 80);
    }
    await wait(t, 200);
    expect(lines, hasLength(2));
    expect(lines.last, contains('0 repeats, 70 new presses'));
  });

  testWidgets('ordinary use says nothing', (t) async {
    await hold(t, left, 3000);
    await wait(t, 300);
    for (var i = 0; i < 40; i++) {
      press(left);
      await wait(t, 60);
      up(left);
      await wait(t, 200);
    }
    press(LogicalKeyboardKey.select);
    up(LogicalKeyboardKey.select);
    await wait(t, 2000);
    expect(lines, isEmpty);
  });

  testWidgets('Down through a list: one quiet line at most', (t) async {
    for (var i = 0; i < 5; i++) {
      await hold(t, down, 12000);
      await wait(t, 300);
    }
    expect(lines, hasLength(1));
    expect(lines.single, startsWith('KeyFlood: Down held 12.0 s ('));
  });

  testWidgets('Down that never stops is told', (t) async {
    await hold(t, down, 21000, release: false);
    expect(lines.single, contains('Down keeps coming for 20.0 s'));
    await wait(t, 1600);
    expect(lines, hasLength(2));
  });

  testWidgets('a few runs per app run, no answer about the device is fine',
      (t) async {
    log = KeyFloodLog(
        log: lines.add, device: () async => throw 'no', now: () => now);
    for (var i = 0; i < 8; i++) {
      await hold(t, left, 5500);
      await wait(t, 300);
    }
    expect(lines, hasLength(2 * KeyFloodLog.maxRuns));
    expect(lines.first, endsWith('from unknown'));
  });
}
