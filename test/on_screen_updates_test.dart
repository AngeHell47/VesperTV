// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/playlist_profile.dart';
import 'package:nox_iptv/services/box_in_use.dart';
import 'package:nox_iptv/services/content_updates.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/services/user_activity.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Computers, iPhone and Apple TV have no closed-app job: while VesperTV is
/// on screen it checks every hour and runs the same on-screen update as
/// Android's job (Julius, 2026-12-12: an Apple TV left open all day never
/// updated, and the next launch asked "Update content now?").
void main() {
  tearDown(() {
    BoxInUse.playerOpen = null;
    BoxInUse.musicPlaying = null;
    BoxInUse.recordingNow = null;
    BoxInUse.multiviewOpen = 0;
    BoxInUse.playerScreens = 0;
    UserActivity.debugNote(null);
  });

  const ok = ContentUpdateOutcome('ok');

  testWidgets('checks every hour while on screen and switched on',
      (tester) async {
    var on = true;
    var runs = 0;
    final checks = OnScreenUpdates(
        enabled: () => on,
        run: () async {
          runs++;
          return ok;
        })
      ..attach();
    await tester.pump(const Duration(minutes: 59));
    expect(runs, 0, reason: 'not before the hour');
    await tester.pump(const Duration(minutes: 1));
    expect(runs, 1);
    await tester.pump(const Duration(hours: 1));
    expect(runs, 2);
    // Switched off: the clock goes on, nothing runs.
    on = false;
    await tester.pump(const Duration(hours: 2));
    expect(runs, 2);
    expect(checks.waiting, isTrue);
    checks.dispose();
  });

  testWidgets('one run at a time: a slow update is never doubled',
      (tester) async {
    final release = Completer<void>();
    var runs = 0;
    final checks = OnScreenUpdates(
        enabled: () => true,
        every: const Duration(minutes: 1),
        run: () async {
          runs++;
          await release.future;
          return ok;
        })
      ..attach();
    await tester.pump(const Duration(minutes: 1));
    expect(runs, 1);
    await checks.tick(); // a second tick while the first runs
    await tester.pump(const Duration(minutes: 5));
    expect(runs, 1, reason: 'the next hour counts from the end of the run');
    release.complete();
    await tester.pump();
    await tester.pump(const Duration(minutes: 1));
    expect(runs, 2);
    checks.dispose();
  });

  testWidgets('the clock stops in the background, a full hour once back',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    var runs = 0;
    final checks = OnScreenUpdates(
        enabled: () => true,
        run: () async {
          runs++;
          return ok;
        })
      ..attach();
    await tester.pump(const Duration(minutes: 50));
    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pump(const Duration(hours: 3));
    expect(runs, 0, reason: 'nothing in the background');
    expect(checks.waiting, isFalse);
    for (final s in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pump(const Duration(minutes: 30));
    expect(runs, 0, reason: 'a full hour from coming back');
    await tester.pump(const Duration(minutes: 30));
    expect(runs, 1);
    checks.dispose();
  });

  group('the mpv players count as in use', () {
    final now = DateTime(2026, 12, 12, 20);

    test('a full-screen player (DesktopPlayerScreen)', () {
      UserActivity.debugNote(null);
      expect(BoxInUse.current(now), isNull);
      BoxInUse.playerScreens = 1;
      expect(BoxInUse.current(now), 'player');
    });

    test('Multiview (DesktopMultiviewScreen), V-Musik, the mini player', () {
      BoxInUse.multiviewOpen = 1;
      expect(BoxInUse.current(now), 'multiview');
      BoxInUse.multiviewOpen = 0;
      BoxInUse.musicPlaying = () => true;
      expect(BoxInUse.current(now), 'music');
      BoxInUse.musicPlaying = null;
      // main.dart: the guide preview / mini player (DesktopMiniPlayer).
      BoxInUse.playerOpen = () => true;
      expect(BoxInUse.current(now), 'player');
    });
  });

  group('the same update and rules as Android\'s job on screen', () {
    late StorageService storage;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      storage = StorageService();
      await storage.init();
      await storage.setPlaylists([
        PlaylistProfile(
            id: 'a',
            name: 'a',
            mode: 'xtream',
            epgUrl: 'http://x/epg.xml',
            sortOrder: 0,
            syncFrequencyHours: 6,
            createdAt: DateTime(2026)),
      ]);
      UserActivity.debugNote(null);
    });

    Future<ContentUpdateOutcome> check(List<String> steps) =>
        ContentUpdates.runInApp(
          storage: storage,
          onScreen: true,
          refreshGuide: () async {
            steps.add('guide');
            return true;
          },
          syncPlaylists: (stop) async {
            steps.add('sync');
            return (1, 1);
          },
        );

    test('an mpv player open: busy, nothing loaded', () async {
      BoxInUse.playerScreens = 1;
      final steps = <String>[];
      expect((await check(steps)).result, 'busy(in_use)');
      expect(steps, isEmpty);
      expect(ContentUpdates.lastInUse, 'player');
    });

    test('the remote 10 minutes ago: busy', () async {
      UserActivity.debugNote(
          DateTime.now().subtract(const Duration(minutes: 10)));
      final steps = <String>[];
      expect((await check(steps)).result, 'busy(in_use)');
      expect(steps, isEmpty);
    });

    test('nobody at it: the guide and the due playlists update', () async {
      final steps = <String>[];
      expect((await check(steps)).result, 'ok');
      expect(steps, ['guide', 'sync']);
      expect(ContentUpdates.screenDiagnostics(storage),
          contains('not in use, ran'));
    });
  });
}
