// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/screens/music/music_now_playing.dart';
import 'package:nox_iptv/screens/music/music_widgets.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/music/music_engine.dart' show MusicRepeat;
import 'package:nox_iptv/services/music/music_library.dart';
import 'package:nox_iptv/services/music/music_look.dart';
import 'package:nox_iptv/services/music/music_models.dart';
import 'package:nox_iptv/services/music/music_player.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// V-Musik's phone Now playing: the controls are an overlay on the cover,
/// like the phone video player's (owner: "That part should be an overlay
/// similar to the stream playback. This way we can tuck the pill down and
/// clean the screen").
void main() {
  late StorageService storage;
  late AppPreferences prefs;

  const songs = [
    MusicTrack(
        videoId: 'v1',
        title: 'Blinding Lights',
        artists: [MusicArtistRef('The Weeknd')],
        thumbnail: 'https://lh3.googleusercontent.com/cover=w544-h544-l90-rj'),
    MusicTrack(
        videoId: 'v2',
        title: 'Starboy',
        artists: [MusicArtistRef('The Weeknd')],
        thumbnail: 'https://lh3.googleusercontent.com/cover2=w544-h544-l90-rj'),
  ];

  Future<void> setUpApp({bool tv = false, bool playing = true}) async {
    SharedPreferences.setMockInitialValues({});
    storage = StorageService();
    await storage.init();
    MusicLibrary.instance = MusicLibrary(storage);
    MusicPlayer.storageHook = storage;
    MusicLook.instance = MusicLook();
    await storage.setMusicQueue(jsonEncode({
      'songs': [for (final s in songs) s.toJson()],
      'index': 0,
      'positionMs': 0,
    }));
    MusicPlayer.instance.restore();
    MusicPlayer.instance.playWhenReady = playing;
    MusicPlayer.instance.shuffle = false;
    MusicPlayer.instance.repeat = MusicRepeat.off;
    prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = tv;
  }

  tearDown(() {
    MusicLibrary.instance = null;
    MusicPlayer.storageHook = null;
    MusicPlayer.instance.debugReset();
    MusicLook.instance = MusicLook();
  });

  Future<void> show(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ChangeNotifierProvider.value(
        value: prefs, child: const MaterialApp(home: MusicNowPlaying())));
    await tester.pump(const Duration(milliseconds: 100));
  }

  Finder button(String label) => find.bySemanticsLabel(label);

  /// Where the overlay is: its opacity.
  double overlayOpacity(WidgetTester tester) =>
      tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity;

  bool overlayIgnoresTaps(WidgetTester tester) => tester
      .widget<IgnorePointer>(find
          .descendant(
              of: find.byType(AnimatedOpacity),
              matching: find.byType(IgnorePointer))
          .first)
      .ignoring;

  Rect rectOf(WidgetTester tester, Finder f) => tester.getRect(f.first);

  testWidgets('phone: no controls row in the page, the overlay at open',
      (tester) async {
    await setUpApp();
    await show(tester, const Size(390, 844));
    expect(overlayOpacity(tester), 1);
    expect(overlayIgnoresTaps(tester), isFalse);
    // The five buttons are over the cover, none below the seek bar.
    final cover = rectOf(tester, find.byType(MusicArt));
    for (final label in ['Shuffle', 'Previous', 'Pause', 'Next', 'Repeat']) {
      final r = rectOf(tester, button(label));
      expect(cover.contains(r.center), isTrue, reason: label);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'phone: hidden 4 s after open while playing; a tap shows it, '
      'a tap while shown hides it', (tester) async {
    await setUpApp();
    await show(tester, const Size(390, 844));
    await tester.pump(const Duration(seconds: 3));
    expect(overlayOpacity(tester), 1);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(overlayOpacity(tester), 0);
    expect(overlayIgnoresTaps(tester), isTrue);
    // A tap on the cover shows it.
    await tester.tapAt(
        rectOf(tester, find.byType(MusicArt)).topLeft + const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(overlayOpacity(tester), 1);
    // A touch keeps it up: 3 s, touch, 3 s more.
    await tester.pump(const Duration(seconds: 3));
    await tester.tapAt(
        rectOf(tester, find.byType(MusicArt)).topLeft + const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(overlayOpacity(tester), 0, reason: 'a tap while shown hides it');
    await tester.tapAt(
        rectOf(tester, find.byType(MusicArt)).topLeft + const Offset(10, 10));
    await tester.pump(const Duration(seconds: 3));
    await tester.tap(button('Shuffle'), warnIfMissed: false);
    await tester.pump(const Duration(seconds: 3));
    expect(overlayOpacity(tester), 1,
        reason: 'a touch on a button restarts the 4 s');
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(overlayOpacity(tester), 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('phone: stays up while paused', (tester) async {
    await setUpApp(playing: false);
    await show(tester, const Size(390, 844));
    await tester.pump(const Duration(seconds: 10));
    expect(overlayOpacity(tester), 1);
    expect(button('Play'), findsOneWidget);
  });

  testWidgets('phone: the buttons work', (tester) async {
    await setUpApp();
    await show(tester, const Size(390, 844));
    final player = MusicPlayer.instance;
    await tester.tap(button('Shuffle'));
    await tester.pump();
    expect(player.shuffle, isTrue);
    await tester.tap(button('Repeat'));
    await tester.pump();
    expect(player.repeat, MusicRepeat.all);
    // Pause: it pauses, and the overlay stays up from then.
    await tester.tap(button('Pause'));
    await tester.pump();
    expect(player.playWhenReady, isFalse);
    await tester.pump(const Duration(seconds: 6));
    expect(overlayOpacity(tester), 1);
    expect(button('Play'), findsOneWidget);
    expect(button('Previous'), findsOneWidget);
    expect(button('Next'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('phone: with a panel open, a small previous / play / next row',
      (tester) async {
    await setUpApp();
    await show(tester, const Size(390, 844));
    expect(find.byType(MusicArt), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Up next'));
    await tester.pumpAndSettle();
    // No overlay, no shuffle / repeat; three 44 px buttons under the bar.
    expect(find.byType(AnimatedOpacity), findsNothing);
    expect(button('Shuffle'), findsNothing);
    expect(button('Repeat'), findsNothing);
    for (final label in ['Previous', 'Pause', 'Next']) {
      final r = rectOf(tester, button(label));
      // 44 px buttons in their tap area.
      expect(r.height, inInclusiveRange(44, 52), reason: label);
    }
    await tester.tap(button('Pause'));
    await tester.pump();
    expect(MusicPlayer.instance.playWhenReady, isFalse);
    // Back to the cover: the overlay again.
    await tester.tap(find.bySemanticsLabel('Now playing'));
    await tester.pumpAndSettle();
    expect(find.byType(AnimatedOpacity), findsOneWidget);
    expect(overlayOpacity(tester), 1, reason: 'paused: stays up');
    // The player's save-soon timer.
    await tester.pump(const Duration(seconds: 3));
    expect(tester.takeException(), isNull);
  });

  testWidgets('the cover grew, the panel pill is tucked down', (tester) async {
    await setUpApp();
    await show(tester, const Size(390, 844));
    final cover = rectOf(tester, find.byType(MusicArt));
    // Was min(width - 48, height * 0.42) = 342 on a 390 x 844 phone: the
    // width is the limit, the cover is as wide as it can be.
    expect(cover.width, 342);
    // No empty band: the panel pill sits right under the seek bar's group
    // and near the bottom edge.
    final pill = rectOf(tester, find.bySemanticsLabel('Now playing'));
    expect(844 - pill.bottom, lessThan(40));
  });

  testWidgets('TV: the controls in the band under the cover, no overlay',
      (tester) async {
    await setUpApp(tv: true);
    await show(tester, const Size(1920, 1080));
    for (final label in ['Shuffle', 'Previous', 'Pause', 'Next', 'Repeat']) {
      expect(button(label), findsOneWidget, reason: label);
    }
    // TV's band (owner, 2026-12-12): along the bottom, never over the cover.
    final cover = rectOf(tester, find.byType(MusicArt));
    expect(rectOf(tester, button('Pause')).top,
        greaterThanOrEqualTo(cover.bottom));
  });

  testWidgets('a landscape tablet keeps the old controls', (tester) async {
    await setUpApp();
    await show(tester, const Size(1024, 600));
    expect(find.byType(AnimatedOpacity), findsNothing);
    expect(button('Shuffle'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final size in [
    const Size(360, 640),
    const Size(390, 844),
    const Size(430, 932)
  ]) {
    testWidgets(
        'no overflow at ${size.width.toInt()}x${size.height.toInt()}, '
        'cover and panels', (tester) async {
      await setUpApp();
      await show(tester, size);
      expect(tester.takeException(), isNull);
      final cover = rectOf(tester, find.byType(MusicArt));
      expect(cover.left, greaterThanOrEqualTo(0));
      expect(cover.right, lessThanOrEqualTo(size.width));
      expect(cover.bottom, lessThanOrEqualTo(size.height));
      for (final label in ['Shuffle', 'Previous', 'Pause', 'Next', 'Repeat']) {
        final r = rectOf(tester, button(label));
        expect(cover.inflate(1).contains(r.topLeft), isTrue, reason: label);
        expect(cover.inflate(1).contains(r.bottomRight), isTrue, reason: label);
      }
      for (final panel in ['Lyrics', 'Up next', 'Sound', 'Info']) {
        await tester.tap(find.bySemanticsLabel(panel));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: panel);
        await tester.tap(find.bySemanticsLabel(panel));
        await tester.pumpAndSettle();
      }
    });
  }

  // A phone on its side: the wide page, controls in the column on the right.
  for (final size in [const Size(844, 390), const Size(932, 430)]) {
    testWidgets(
        'landscape ${size.width.toInt()}x${size.height.toInt()}: fits, art '
        'view and all four panels', (tester) async {
      await setUpApp();
      await show(tester, size);
      expect(tester.takeException(), isNull);
      expect(find.byType(AnimatedOpacity), findsNothing);
      for (final label in ['Shuffle', 'Previous', 'Pause', 'Next', 'Repeat']) {
        final r = rectOf(tester, button(label));
        expect(r.bottom, lessThanOrEqualTo(size.height), reason: label);
        expect(r.right, lessThanOrEqualTo(size.width), reason: label);
      }
      for (final panel in ['Lyrics', 'Up next', 'Sound', 'Info']) {
        await tester.tap(find.bySemanticsLabel(panel));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: panel);
        await tester.tap(find.bySemanticsLabel(panel));
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets("a 960x540 TV: the panels at the band's right end",
      (tester) async {
    await setUpApp(tv: true);
    await show(tester, const Size(960, 540));
    expect(tester.takeException(), isNull);
    // TV's band: the transport in the middle, the panels on the same line
    // at its right end.
    final controls = rectOf(tester, button('Pause'));
    final panels = rectOf(tester, find.bySemanticsLabel('Now playing'));
    expect(panels.left, greaterThan(controls.right));
    expect((panels.center.dy - controls.center.dy).abs(), lessThan(10));
  });
}
