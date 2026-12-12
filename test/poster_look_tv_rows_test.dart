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
import 'package:nox_iptv/utils/desktop_platform.dart';
import 'package:nox_iptv/utils/poster_look.dart';
import 'package:nox_iptv/widgets/poster_card.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The TV home's Movies rows with the poster look at its biggest (150 %,
/// height +30 %) on a 960 x 540 box and at 1280 x 720: the remote walks a
/// row and between rows, and the focused card always shows whole.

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
  tearDown(() => PosterLook.current = PosterLook.standard);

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

  PosterCard? focusedCard(WidgetTester tester) {
    final cards = find.byType(PosterCard);
    for (var i = 0; i < cards.evaluate().length; i++) {
      if (nodeOf(tester, cards.at(i)).hasPrimaryFocus) {
        return tester.widget<PosterCard>(cards.at(i));
      }
    }
    return null;
  }

  /// The focused card's drawn artwork + title (the InkWell, zoom included).
  Rect focusedRect(WidgetTester tester) {
    final c = focusedCard(tester)!;
    return tester.getRect(find
        .descendant(of: find.byWidget(c), matching: find.byType(InkWell))
        .first);
  }

  for (final (screen, wide, standard) in [
    (const Size(960, 540), false, false),
    (const Size(960, 540), true, false),
    (const Size(1280, 720), false, false),
    (const Size(1280, 720), true, false),
    (const Size(960, 540), false, true),
    (const Size(960, 540), true, true),
    (const Size(1280, 720), false, true),
    (const Size(1280, 720), true, true),
  ]) {
    testWidgets(
        'Movies rows at ${standard ? 'the standard look' : '150 % + height 30 %'}'
        ' on ${screen.width.round()}x'
        '${screen.height.round()}${wide ? ', wide' : ''}', (tester) async {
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
      if (!standard) {
        prefs.setPosterLook(PosterLook(
            sizeStep: PosterLook.sizeSteps.length - 1,
            heightStep: PosterLook.shapeSteps.length - 1));
      }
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

      // Into the rows: the first card of the first row.
      nodeOf(tester, find.byType(PosterCard).first).requestFocus();
      await settle(tester);
      final banner = find
          .byWidgetPredicate((w) => w.runtimeType.toString() == '_BrowseHero');
      // ignore: avoid_print
      print('VALUE tv ${screen.width.round()}x${screen.height.round()} '
          'wide=$wide standard=$standard banner '
          '${banner.evaluate().isEmpty ? 0 : tester.getSize(banner).height}');
      if (standard) {
        // Today's banner exactly: a computer's third of the window (these
        // tests run as one; a box's 210 is the same rule, fitBanner's test),
        // + its 18 px gap.
        final usual =
            isDesktop ? (screen.height * 0.32).clamp(220.0, 480.0) : 210.0;
        expect(tester.getSize(banner).height, closeTo(usual + 18, 0.01));
        // Only the banner here: at the standard look the rows are today's
        // (wide cards in a 540-high computer window already cut the next
        // row before the poster look existed).
        expect(tester.takeException(), isNull);
        return;
      }
      final start = focusedCard(tester)!.title;
      final group = start.split(' ').first;
      final screenRect = Offset.zero & screen;
      bool whole(Rect r) =>
          r.left >= -0.5 &&
          r.top >= -0.5 &&
          r.right <= screen.width + 0.5 &&
          r.bottom <= screen.height + 0.5;
      // ignore: avoid_print
      print('MEASURE ${screen.width.round()}x${screen.height.round()} '
          'wide=$wide card=${focusedRect(tester)} screen=$screenRect');
      expect(whole(focusedRect(tester)), isTrue,
          reason: 'first: ${focusedRect(tester)}');
      // Down to the next row's first card and Up back, the card whole.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(tester);
      final below = focusedCard(tester)!.title;
      expect(below.startsWith(group), isFalse);
      expect(whole(focusedRect(tester)), isTrue,
          reason: 'Down: ${focusedRect(tester)}');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await settle(tester);
      expect(focusedCard(tester)!.title, start);
      expect(whole(focusedRect(tester)), isTrue,
          reason: 'Up: ${focusedRect(tester)}');
      // Right x20 along the row: each card whole on screen.
      for (var i = 1; i <= 20; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await settle(tester);
        expect(focusedCard(tester)!.title, '$group $i');
        expect(whole(focusedRect(tester)), isTrue,
            reason: 'Right $i: ${focusedRect(tester)}');
      }
      expect(tester.takeException(), isNull);
    });
  }
}
