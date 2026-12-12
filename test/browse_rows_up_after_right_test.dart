// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/epg_program.dart';
import 'package:nox_iptv/models/m3u_group.dart';
import 'package:nox_iptv/models/xtream_series.dart';
import 'package:nox_iptv/screens/tv_home_screen.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/device_memory_service.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/playback_service.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/services/viewer_profile_service.dart';
import 'package:nox_iptv/utils/constants.dart';
import 'package:nox_iptv/widgets/poster_card.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Up / Down between the TV home's Movies rows after walking along a row
/// (2026-12-12). Up / Down land on the card the row was last on (owner,
/// 1276: "Hit down by accident. I click up again to go back where I was"),
/// else on its first card; that first card can have left the lazy list
/// (~13 Rights), when Up did nothing ("BrowseFocus: row 0 not built"): the
/// row goes back to its start first.

class _Storage extends StorageService {
  @override
  Future<void> writeCacheFile(String name, String content) async {}
}

Channel _movie(String id, String name, String group) => Channel(
    id: 'p::$id',
    rawId: id,
    playlistId: 'p',
    name: name,
    group: group,
    url: 'https://example.com/$id.mp4',
    onDemand: true);

class _Movies extends PlaylistManager {
  _Movies(StorageService storage) : super(storage, CatalogDatabase());

  final groups = [
    for (final g in ['Action', 'Drama', 'Comedy'])
      M3uGroup(title: g, playlistId: 'p', channels: [
        for (var i = 0; i < 26; i++) _movie('$g$i', '$g $i', g),
      ]),
  ];

  @override
  List<M3uGroup> get vodGroups => groups;

  @override
  bool isPlaylistEnabled(String playlistId) => playlistId == 'p';

  @override
  bool canSeeMovie(Channel movie) => true;

  @override
  Future<Map<String, XtreamSeries>> seriesByIds(List<String> ids) async =>
      const {};
}

class _NoGuide extends EpgService {
  _NoGuide(super.storage);

  @override
  List<EpgProgram> getPrograms(String channelId) => [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    DeviceTypeService.television = true;
    addTearDown(() => DeviceTypeService.television = false);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler(
            'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
            (_) async => const StandardMessageCodec().encodeMessage([null]));
  });

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
  }

  /// A card's own focus node (its InkWell's).
  FocusNode nodeOf(WidgetTester tester, Finder card) => tester
      .widget<Focus>(find
          .descendant(
              of: find.descendant(of: card, matching: find.byType(InkWell)),
              matching: find.byType(Focus))
          .first)
      .focusNode!;

  String? focusedTitle(WidgetTester tester) {
    final cards = find.byType(PosterCard);
    for (var i = 0; i < cards.evaluate().length; i++) {
      if (nodeOf(tester, cards.at(i)).hasPrimaryFocus) {
        return tester.widget<PosterCard>(cards.at(i)).title;
      }
    }
    return null;
  }

  Rect focusedRect(WidgetTester tester) {
    final cards = find.byType(PosterCard);
    for (var i = 0; i < cards.evaluate().length; i++) {
      if (nodeOf(tester, cards.at(i)).hasPrimaryFocus) {
        return tester.getRect(find
            .descendant(of: cards.at(i), matching: find.byType(InkWell))
            .first);
      }
    }
    return Rect.zero;
  }

  for (final (screen, wide) in [
    (const Size(960, 540), false),
    (const Size(960, 540), true),
    (const Size(1280, 720), false),
  ]) {
    testWidgets(
        'Up / Down after Right x20 (${screen.width.round()}x'
        '${screen.height.round()}${wide ? ', wide' : ''})', (tester) async {
      tester.view.physicalSize = screen;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues(
          {AppConstants.keyShowClock: false});
      final storage = _Storage();
      await storage.init();
      final prefs = AppPreferences(storage);
      await prefs.init();
      prefs.isTelevision = true;
      prefs.keepGroupsOpen = true;
      prefs.setHideWhatsNew(true);
      prefs.setWideCards(wide);
      final playlist = _Movies(storage);
      final playback = PlaybackService(storage, playlist);
      final epg = _NoGuide(storage);
      final viewers = ViewerProfileService(storage, playlist, playback);
      await tester.pumpWidget(MultiProvider(providers: [
        Provider<StorageService>.value(value: storage),
        ChangeNotifierProvider.value(value: prefs),
        ChangeNotifierProvider<PlaylistManager>.value(value: playlist),
        ChangeNotifierProvider.value(value: playback),
        ChangeNotifierProvider<EpgService>.value(value: epg),
        ChangeNotifierProvider.value(value: viewers),
      ], child: const MaterialApp(home: TvHomeScreen(initialTab: 'Movies'))));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        playback.dispose();
        viewers.dispose();
        playlist.dispose();
        prefs.dispose();
        epg.dispose();
        await tester.pump();
      });
      // These tests run as a computer (cards 1.26x): wide cards in a
      // 540-high window never fit whole under the banner, before this fix
      // too (claude/poster-look's measurements). Only the focus is checked
      // there.
      final cut = wide && screen.height < 600;
      bool whole(Rect r) =>
          cut ||
          r.left >= -0.5 &&
              r.top >= -0.5 &&
              r.right <= screen.width + 0.5 &&
              r.bottom <= screen.height + 0.5;

      nodeOf(tester, find.byType(PosterCard).first).requestFocus();
      await settle(tester);
      final first = focusedTitle(tester)!;
      final group = first.split(' ').first;
      expect(first, '$group 0');

      Future<void> press(LogicalKeyboardKey key, [int times = 1]) async {
        for (var i = 0; i < times; i++) {
          await tester.sendKeyEvent(key);
          await settle(tester);
        }
      }

      // Along the first row, then down to the next row's first card (never
      // visited: its first card).
      await press(LogicalKeyboardKey.arrowRight, 20);
      expect(focusedTitle(tester), '$group 20');
      await press(LogicalKeyboardKey.arrowDown);
      final below = focusedTitle(tester)!;
      expect(below.startsWith(group), isFalse);
      expect(below.endsWith(' 0'), isTrue);
      final rowTwo = below.split(' ').first;
      // Up: back where the first row was, card 20, whole on screen.
      await press(LogicalKeyboardKey.arrowUp);
      expect(focusedTitle(tester), '$group 20');
      expect(whole(focusedRect(tester)), isTrue,
          reason: 'Up: ${focusedRect(tester)}');
      // Down: the second row's place (its first card).
      await press(LogicalKeyboardKey.arrowDown);
      expect(focusedTitle(tester), below);
      // Along the second row, Up, Down: each row keeps its own place.
      await press(LogicalKeyboardKey.arrowRight, 12);
      expect(focusedTitle(tester), '$rowTwo 12');
      await press(LogicalKeyboardKey.arrowUp);
      expect(focusedTitle(tester), '$group 20');
      await press(LogicalKeyboardKey.arrowDown);
      expect(focusedTitle(tester), '$rowTwo 12');
      expect(whole(focusedRect(tester)), isTrue,
          reason: 'Down: ${focusedRect(tester)}');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Up onto a row scrolled along but never focused: its first card',
      (tester) async {
    const screen = Size(1280, 720);
    tester.view.physicalSize = screen;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({AppConstants.keyShowClock: false});
    final storage = _Storage();
    await storage.init();
    final prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = true;
    prefs.keepGroupsOpen = true;
    prefs.setHideWhatsNew(true);
    final playlist = _Movies(storage);
    final playback = PlaybackService(storage, playlist);
    final epg = _NoGuide(storage);
    final viewers = ViewerProfileService(storage, playlist, playback);
    await tester.pumpWidget(MultiProvider(providers: [
      Provider<StorageService>.value(value: storage),
      ChangeNotifierProvider.value(value: prefs),
      ChangeNotifierProvider<PlaylistManager>.value(value: playlist),
      ChangeNotifierProvider.value(value: playback),
      ChangeNotifierProvider<EpgService>.value(value: epg),
      ChangeNotifierProvider.value(value: viewers),
    ], child: const MaterialApp(home: TvHomeScreen(initialTab: 'Movies'))));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      playback.dispose();
      viewers.dispose();
      playlist.dispose();
      prefs.dispose();
      epg.dispose();
      await tester.pump();
    });
    final group = tester
        .widget<PosterCard>(find.byType(PosterCard).first)
        .title
        .split(' ')
        .first;
    Finder card(String title) =>
        find.byWidgetPredicate((w) => w is PosterCard && w.title == title);
    // The first row scrolled far along by touch, no focus on it: its first
    // card leaves the lazy list.
    await tester.dragFrom(
        tester.getCenter(card('$group 2')), const Offset(-2600, 0));
    await settle(tester);
    expect(card('$group 0'), findsNothing);
    // The second row's first card, then Up.
    final second = find
        .byType(PosterCard)
        .evaluate()
        .map((e) => (e.widget as PosterCard).title)
        .firstWhere((t) => !t.startsWith(group));
    nodeOf(tester, card(second)).requestFocus();
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(tester);
    expect(focusedTitle(tester), '$group 0');
    expect(tester.takeException(), isNull);
  });
}
