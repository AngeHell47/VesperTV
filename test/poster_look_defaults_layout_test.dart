// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/archive_models.dart';
import 'package:nox_iptv/models/hub_collection.dart';
import 'package:nox_iptv/screens/archive_screen.dart';
import 'package:nox_iptv/screens/hub_folder_screen.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/archive_service.dart';
import 'package:nox_iptv/services/hub_digital_releases.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/poster_look.dart';
import 'package:nox_iptv/utils/route_observer.dart';
import 'package:nox_iptv/widgets/hub_spotlight.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The poster look's banner shrink never touches the standard look: every
/// banner above rows of cards keeps exactly today's height (Julius's review,
/// 2026-12-12: "if today's layout already lets the first row peek under the
/// hero, room < usual and the hero would shrink for everyone").

const _source = ArchiveSource(
  manifestUrl: 'https://example.com/manifest.json',
  name: 'Look',
  catalogs: [
    ArchiveCatalog(type: ArchiveType.movie, id: 'popular', name: 'Popular')
  ],
);

List<ArchiveMeta> _items(String row) => [
      for (var i = 0; i < 12; i++)
        ArchiveMeta(
            id: 'm$row-$i',
            type: ArchiveType.movie,
            name: 'Title $row-$i',
            year: '2026')
    ];

class _Rows extends ArchiveService {
  _Rows(super.storage, {this.slideshow = false});
  final bool slideshow;
  final entries = [
    for (var r = 0; r < 3; r++)
      ArchiveRow(
          source: _source,
          catalog: ArchiveCatalog(
              type: ArchiveType.movie, id: 'catalog$r', name: 'Catalog $r'),
          items: _items('$r')),
  ];
  @override
  List<ArchiveSource> get enabledSources => [_source];
  @override
  List<ArchiveSource> get sources => [_source];
  @override
  Future<void> open() async {}
  @override
  List<ArchiveRow> rows(ArchiveType type, {bool includeHidden = false}) =>
      entries;
  @override
  bool canSearch(ArchiveType type) => false;
  @override
  bool isFavorite(ArchiveSource source, ArchiveMeta meta) => false;
  @override
  Future<void> loadMore(ArchiveRow row, {bool notify = true}) async {}
  @override
  ArchiveSource? get whatsNewSource =>
      slideshow ? HubDigitalReleases.source : null;
  @override
  Future<List<ArchiveMeta>> whatsNew(ArchiveType type) async =>
      slideshow ? _items('new') : const [];
  // A collection page.
  @override
  List<ArchiveRow> folderRows(HubFolder folder) => entries;
  @override
  bool folderLoading(HubFolder folder) => false;
  @override
  List<(ArchiveSource, ArchiveCatalog)> folderCatalogs(HubFolder folder) =>
      [for (final r in entries) (_source, r.catalog)];
  @override
  Future<void> loadFolder(HubFolder folder) async {}
}

const _folder = HubFolder(id: 'netflix', title: 'Netflix', sources: []);

void main() {
  tearDown(() => PosterLook.current = PosterLook.standard);

  test('the standard look always keeps the usual banner, on any screen', () {
    for (final usual in [96.0, 150.0, 200.0, 210.0, 220.0, 380.0]) {
      for (var available = 0.0; available <= 1600; available += 7) {
        for (final need in [150.0, 259.0, 347.0, 386.5, 600.0]) {
          expect(
              PosterLook.fitBanner(
                  usual: usual,
                  available: available,
                  need: need,
                  standardNeed: need,
                  min: 88,
                  hideBelow: 72),
              usual,
              reason: 'usual $usual available $available need $need');
        }
      }
    }
    // A bigger look: only what the cards grew, and only what's missing.
    expect(
        PosterLook.fitBanner(
            usual: 200, available: 478, need: 300, standardNeed: 259),
        178);
    expect(
        PosterLook.fitBanner(
            usual: 200, available: 600, need: 300, standardNeed: 259),
        200);
    // A screen where the standard look already peeked under the banner:
    // the bigger look gives up its growth, not the old overlap too.
    expect(
        PosterLook.fitBanner(
            usual: 200, available: 400, need: 280, standardNeed: 259),
        179);
  });

  Future<_Rows> pump(WidgetTester tester, Size screen, Widget page,
      {bool slideshow = false}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.physicalSize = screen;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => Directory.systemTemp.path);
    SharedPreferences.setMockInitialValues({});
    final storage = StorageService();
    await storage.init();
    final prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = true;
    addTearDown(prefs.dispose);
    final service = _Rows(storage, slideshow: slideshow);
    await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider<ArchiveService>.value(value: service),
          Provider<StorageService>.value(value: storage),
          ChangeNotifierProvider<AppPreferences>.value(value: prefs),
        ],
        child: MaterialApp(
            navigatorObservers: [appRouteObserver],
            theme: ThemeData.dark(),
            home: page)));
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
    return service;
  }

  /// The remote on the rows (a slideshow gives the hero's place back).
  Future<void> intoRows(WidgetTester tester, Finder hero) async {
    // From the rail: Right = the slideshow's Play, then Down = the rows.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    for (var i = 0; i < 6 && hero.evaluate().isEmpty; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }
  }

  for (final screen in const [Size(960, 540), Size(1280, 720)]) {
    final name = '${screen.width.round()}x${screen.height.round()}';
    for (final slideshow in [false, true]) {
      testWidgets(
          'Media Hub hero stays 200 at the standard look on $name, '
          "What's New ${slideshow ? 'on' : 'off'}", (tester) async {
        final service = await pump(tester, screen, const ArchiveScreen(),
            slideshow: slideshow);
        final hero = find.byKey(const ValueKey('hub-hero'));
        await tester.pumpAndSettle();
        if (slideshow) {
          // The slideshow is up at first (in the hero's place).
          expect(find.byType(HubSpotlight), findsOneWidget);
        }
        if (slideshow) await intoRows(tester, hero);
        await tester.pumpAndSettle();
        expect(hero, findsOneWidget);
        expect(tester.getSize(hero).height, 200);
        // ignore: avoid_print
        print('VALUE hub $name slideshow=$slideshow hero '
            '${tester.getSize(hero).height}');
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        service.dispose();
      });
    }

    testWidgets('collection page hero stays 200 at the standard look on $name',
        (tester) async {
      final service = await pump(tester, screen,
          const HubFolderScreen(folder: _folder, collection: 'TV'));
      final hero = find.byKey(const ValueKey('collection-hero'));
      expect(hero, findsOneWidget);
      expect(tester.getSize(hero).height, 200);
      // ignore: avoid_print
      print('VALUE collection $name hero ${tester.getSize(hero).height}');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      service.dispose();
    });
  }
}
