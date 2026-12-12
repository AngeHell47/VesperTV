// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nox_iptv/models/archive_models.dart';
import 'package:nox_iptv/screens/home_screen.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/archive_api_service.dart';
import 'package:nox_iptv/services/archive_cache.dart';
import 'package:nox_iptv/services/archive_service.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/home_rows.dart';
import 'package:nox_iptv/services/playback_service.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/services/viewer_profile_service.dart';
import 'package:nox_iptv/utils/poster_look.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'native_live_zap_test.dart' show ZapStorage;
import 'wide_guide_back_test.dart' show GuidePlaylist;

/// Home's rows with the poster look at its biggest (150 %, height +30 %):
/// a focused card shows whole under Home's hero on a 960 x 540 box and at
/// 1280 x 720 (the hero makes room).

class _Cache extends ArchiveCache {
  @override
  Future<List<ArchiveMeta>> read(
          String sourceKey, ArchiveCatalog catalog) async =>
      const [];

  @override
  Future<DateTime?> fetchedAt(String sourceKey, ArchiveCatalog catalog) async =>
      null;

  @override
  Future<void> write(String sourceKey, ArchiveCatalog catalog,
      List<ArchiveMeta> items) async {}
}

const _lists = ArchiveSource(
  manifestUrl: 'https://lists.example/x/manifest.json',
  name: 'My lists',
  addonId: 'lists',
  listOnly: true,
  catalogs: [
    ArchiveCatalog(type: ArchiveType.movie, id: 'one', name: 'Row one'),
    ArchiveCatalog(type: ArchiveType.movie, id: 'two', name: 'Row two'),
  ],
);

ArchiveService _hub(StorageService storage) =>
    ArchiveService(storage, cache: _Cache(),
        api: ArchiveApiService(client: MockClient((r) async {
      final row = r.url.path.contains('two') ? 'B' : 'A';
      final metas = [
        for (var i = 0; i < 12; i++)
          {'id': 'tt$row$i', 'type': 'movie', 'name': 'Film $row$i'}
      ];
      return http.Response.bytes(
          utf8.encode(jsonEncode({'metas': metas})), 200);
    })));

String _keyOf(ArchiveService hub, String name) => [
      for (final t in ArchiveType.values) ...hub.rows(t, includeHidden: true)
    ].firstWhere((r) => r.title == name).key;

void main() {
  tearDown(() => PosterLook.current = PosterLook.standard);

  Finder card(String title) => find.ancestor(
      of: find.text(title),
      matching: find
          .byWidgetPredicate((w) => w.runtimeType.toString() == '_HomeCard'));

  /// The drawn card: its picture (the AnimatedContainer) + title.
  Rect drawn(WidgetTester tester, String title) =>
      tester.getRect(card(title).first);

  for (final (screen, standard, mini) in const [
    (Size(960, 540), false, true),
    (Size(1280, 720), false, true),
    (Size(960, 540), true, true),
    (Size(960, 540), true, false),
    (Size(1280, 720), true, true),
    (Size(1280, 720), true, false),
  ]) {
    testWidgets(
        'Home at ${standard ? 'the standard look' : '150 % + height 30 %'} on '
        '${screen.width.round()}x${screen.height.round()}, mini player '
        '${mini ? 'on' : 'off'}: Down / Up land on whole cards',
        (tester) async {
      tester.view.physicalSize = screen;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler(
              'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
              (_) async => const StandardMessageCodec().encodeMessage([null]));
      SharedPreferences.setMockInitialValues({});
      final storage = ZapStorage();
      await storage.init();
      await storage.setArchiveSourcesJson(jsonEncode([_lists.toJson()]));
      final hub = _hub(storage);
      await hub.refresh(force: true);
      await storage.setHomeRows([
        HomeRowKind.hubRows.id,
        for (final kind in HomeRowKind.values)
          if (kind != HomeRowKind.hubRows) '-${kind.id}',
      ]);
      await hub.setRowOnHome(_keyOf(hub, 'Row one'), true);
      await hub.setRowOnHome(_keyOf(hub, 'Row two'), true);
      final playlist = GuidePlaylist(storage);
      final playback = PlaybackService(storage, playlist);
      final prefs = AppPreferences(storage);
      await prefs.init();
      prefs.isTelevision = true;
      if (!standard) {
        prefs.setPosterLook(const PosterLook(sizeStep: 8, heightStep: 12));
      }
      prefs.setHomeMiniPlayer(mini);
      final viewers = ViewerProfileService(storage, playlist, playback);
      final epg = EpgService(storage);
      await tester.pumpWidget(MultiProvider(providers: [
        Provider<StorageService>.value(value: storage),
        ChangeNotifierProvider<PlaylistManager>.value(value: playlist),
        ChangeNotifierProvider<PlaybackService>.value(value: playback),
        ChangeNotifierProvider<AppPreferences>.value(value: prefs),
        ChangeNotifierProvider<ViewerProfileService>.value(value: viewers),
        ChangeNotifierProvider<EpgService>.value(value: epg),
        ChangeNotifierProvider<ArchiveService>.value(value: hub),
      ], child: const MaterialApp(home: HomeScreen())));
      await tester.pumpAndSettle();

      bool whole(Rect r) =>
          r.top >= -0.5 &&
          r.left >= -0.5 &&
          r.bottom <= screen.height + 0.5 &&
          r.right <= screen.width + 0.5;
      String? focusedTitle() {
        for (final t in [
          for (var i = 0; i < 12; i++) ...['Film A$i', 'Film B$i']
        ]) {
          final f = card(t);
          if (f.evaluate().isEmpty) continue;
          final node = Focus.maybeOf(tester.element(find
              .descendant(of: f.first, matching: find.byType(InkWell))
              .first));
          if (node?.hasPrimaryFocus ?? false) return t;
          final inner = find.descendant(
              of: find.descendant(of: f.first, matching: find.byType(InkWell)),
              matching: find.byType(Focus));
          if (inner.evaluate().isNotEmpty &&
              (tester.widget<Focus>(inner.first).focusNode?.hasPrimaryFocus ??
                  false)) {
            return t;
          }
        }
        return null;
      }

      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
      }

      // Down from wherever Home starts until a card has the remote.
      for (var i = 0; i < 3 && focusedTitle() == null; i++) {
        await press(LogicalKeyboardKey.arrowDown);
      }
      final first = focusedTitle();
      expect(first, isNotNull);
      // The profiles row is on (one profile); the hero under it.
      expect(prefs.hideProfiles, isFalse);
      final hero = find.byKey(const ValueKey('home-hero'));
      // ignore: avoid_print
      print('VALUE home ${screen.width.round()}x${screen.height.round()} '
          'standard=$standard mini=$mini hero ${tester.getSize(hero).height}');
      if (standard) {
        // Today's hero exactly: a third of the screen (150 to 380).
        expect(tester.getSize(hero).height,
            closeTo((screen.height * 0.34).clamp(150.0, 380.0), 0.01));
      }
      // ignore: avoid_print
      print('MEASURE home ${screen.width.round()}x${screen.height.round()} '
          '$first ${drawn(tester, first!)}');
      expect(whole(drawn(tester, first)), isTrue,
          reason: '$first ${drawn(tester, first)}');
      await press(LogicalKeyboardKey.arrowDown);
      final below = focusedTitle()!;
      // ignore: avoid_print
      print('MEASURE home ${screen.width.round()}x${screen.height.round()} '
          '$below ${drawn(tester, below)}');
      expect(below, isNot(first));
      expect(whole(drawn(tester, below)), isTrue,
          reason: '$below ${drawn(tester, below)}');
      await press(LogicalKeyboardKey.arrowUp);
      expect(focusedTitle(), first);
      expect(whole(drawn(tester, first)), isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      hub.dispose();
    });
  }
}
