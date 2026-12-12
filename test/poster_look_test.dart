import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/profile_copy.dart';
import 'package:nox_iptv/models/viewer_profile.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/constants.dart';
import 'package:nox_iptv/utils/poster_look.dart';
import 'package:nox_iptv/widgets/poster_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Settings > Appearance > Look > Posters > Make it your own (owner,
/// 2026-12-12): card size, rounded corners, spacing and titles, per profile.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => PosterLook.current = PosterLook.standard);

  String profiles(List<String> ids) => jsonEncode([
        ViewerProfile.main().toJson(),
        for (final id in ids)
          ViewerProfile(
                  id: id,
                  name: id,
                  colorIndex: 1,
                  isRestricted: false,
                  createdAt: DateTime(2026))
              .toJson(),
      ]);

  String scoped(String key, String id) =>
      '$key${AppConstants.viewerKeySuffix}$id';

  Future<(StorageService, AppPreferences)> start(
      Map<String, Object> values) async {
    SharedPreferences.setMockInitialValues(values);
    final storage = StorageService();
    await storage.init();
    final prefs = AppPreferences(storage);
    await prefs.init();
    return (storage, prefs);
  }

  group('defaults are exactly the old card', () {
    test('sizes, gap, corners, titles', () {
      const look = PosterLook.standard;
      expect(look.sizePercent, 100);
      expect(look.width, 84);
      expect(look.posterHeight, 120);
      expect(look.titleHeight, 30);
      expect(look.height, 150);
      expect(look.gap, 12);
      expect(look.extraGap, 0);
      expect(look.radius, 10);
      expect(look.showTitles, isTrue);
      expect(look.widthPercent, 0);
      expect(look.heightPercent, 0);
      expect(look.widthFactor, 1);
      expect(look.heightFactor, 1);
      // The old static consts.
      expect(PosterCard.width, 84);
      expect(PosterCard.posterHeight, 120);
      expect(PosterCard.titleHeight, 30);
      expect(PosterCard.height, 150);
      expect(PosterCard.sourceHeight, 14);
      expect(PosterCard.wideCardWidth, 120 * 16 / 9);
      expect(PosterCard.wideStylePosterHeight, 120 * 1.1);
      expect(PosterCard.wideStyleWidth, 120 * 1.1 * 16 / 9);
      expect(PosterCard.wideStyleHeight, 120 * 1.1 + 30 * 1.1);
      expect(PosterCard.gap, 12);
    });

    test('nothing saved = the standard look', () async {
      final (storage, prefs) = await start({});
      expect(prefs.posterLook, PosterLook.standard);
      expect(PosterLook.current, PosterLook.standard);
      expect(prefs.wideCards, isFalse);
      // Saving the standard look stores nothing.
      prefs.setPosterLook(PosterLook.standard);
      expect(storage.getPosterLook(), isNull);
    });

    testWidgets('a default card lays out as before', (tester) async {
      await tester.pumpWidget(_card());
      // 84 wide + 6 each side, 120 + 30 tall.
      expect(tester.getSize(find.byType(PosterCard)), const Size(96, 150));
      expect(_radius(tester), BorderRadius.circular(10));
      expect(find.text('Dune'), findsOneWidget);
    });
  });

  group('each setting changes the card', () {
    testWidgets('size', (tester) async {
      _bigScreen(tester);
      PosterLook.current = const PosterLook(sizeStep: 8); // 150 %
      await tester.pumpWidget(_card());
      final size = tester.getSize(find.byType(PosterCard));
      expect(size.width, closeTo(84 * 1.5 + 12, 0.01));
      expect(size.height, closeTo(150 * 1.5, 0.01));
      PosterLook.current = const PosterLook(sizeStep: 0); // 70 %
      await tester.pumpWidget(_card(key: 2));
      expect(tester.getSize(find.byType(PosterCard)).width,
          closeTo(84 * 0.7 + 12, 0.01));
    });

    testWidgets('corners', (tester) async {
      PosterLook.current = const PosterLook(cornerStep: 0);
      await tester.pumpWidget(_card());
      expect(_radius(tester), BorderRadius.zero);
      PosterLook.current = const PosterLook(cornerStep: 6);
      await tester.pumpWidget(_card(key: 2));
      expect(_radius(tester), BorderRadius.circular(24));
    });

    testWidgets('spacing', (tester) async {
      PosterLook.current = const PosterLook(spacingStep: 6); // 36
      await tester.pumpWidget(_card());
      expect(tester.getSize(find.byType(PosterCard)).width, 84 + 36);
      expect(PosterCard.gap, 36);
      expect(PosterCard.extraGap, 24);
    });

    testWidgets('width and height shape the poster, never the title',
        (tester) async {
      _bigScreen(tester);
      PosterLook.current = const PosterLook(widthStep: 0, heightStep: 12);
      await tester.pumpWidget(_card());
      // 84 x 0.7 wide, 120 x 1.3 tall; the title row stays 30.
      final size = tester.getSize(find.byType(PosterCard));
      expect(size.width, closeTo(84 * 0.7 + 12, 0.01));
      expect(size.height, closeTo(120 * 1.3 + 30, 0.01));
      expect(PosterCard.titleHeight, 30);
      final title = tester.widget<Text>(find.text('Dune'));
      expect(title.style!.fontSize, closeTo(11, 0.001));
      // Wide: 16:9 x the width factor, height x the height factor.
      expect(
          PosterCard.wideStyleWidth, closeTo(120 * 1.1 * 16 / 9 * 0.7, 0.01));
      expect(PosterCard.wideStylePosterHeight, closeTo(120 * 1.3 * 1.1, 0.01));
      final wide = _card(key: 2, wide: true);
      await tester.pumpWidget(wide);
      expect(tester.widget<Text>(find.text('Dune')).style!.fontSize,
          closeTo(11 * 1.1, 0.001));
    });

    testWidgets('titles', (tester) async {
      PosterLook.current = const PosterLook(showTitles: false);
      await tester.pumpWidget(_card());
      expect(find.text('Dune'), findsNothing);
      expect(tester.getSize(find.byType(PosterCard)).height, 120);
      expect(PosterCard.height, 120);
      expect(PosterCard.wideStyleHeight, closeTo(132, 0.01));
    });

    testWidgets('a draft look given to one card wins over the current',
        (tester) async {
      _bigScreen(tester);
      await tester.pumpWidget(
          _card(look: const PosterLook(sizeStep: 8, showTitles: false)));
      expect(tester.getSize(find.byType(PosterCard)).height,
          closeTo(120 * 1.5, 0.01));
      expect(find.text('Dune'), findsNothing);
    });
  });

  group('saved per profile', () {
    testWidgets('only a phone caps the size (and never draws taller)',
        (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 2; // a 960 x 540 TV box: no cap
      addTearDown(tester.view.reset);
      const look = PosterLook(sizeStep: 8, heightStep: 12);
      expect(look.sizePercent, 150);
      expect(look.scale, 1.5);
      expect(look.heightFactor, closeTo(1.3, 1e-9));
      expect(PosterLook.screenMaxSizeStep, 8);
      tester.view.physicalSize = const Size(1170, 2532);
      tester.view.devicePixelRatio = 3; // a phone, 390 x 844
      expect(look.scale, 1.2);
      expect(look.heightFactor, 1);
      expect(PosterLook.screenMaxSizeStep, 5);
      // Shorter / slimmer still apply there.
      expect(const PosterLook(heightStep: 0).heightFactor, closeTo(0.7, 1e-9));
    });

    test('encode / decode, bad values', () {
      const look = PosterLook(
          sizeStep: 1,
          cornerStep: 5,
          spacingStep: 0,
          showTitles: false,
          widthStep: 2,
          heightStep: 11);
      expect(PosterLook.decode(look.encode()), look);
      expect(PosterLook.decode('nonsense'), PosterLook.standard);
      expect(PosterLook.decode('{"size": 99}').sizeStep,
          PosterLook.sizeSteps.length - 1);
      expect(PosterLook.decode('{"size": -4}').sizeStep, 0);
    });

    test('a profile keeps its own look and shape', () async {
      final (storage, prefs) = await start({
        AppConstants.keyViewerProfiles: profiles(['wife']),
      });
      prefs.setPosterLook(const PosterLook(sizeStep: 6));
      prefs.setWideCards(true);
      expect(PosterLook.current.sizePercent, 130);

      await storage.setActiveViewerId('wife');
      prefs.reloadPaletteForViewer();
      expect(prefs.posterLook, PosterLook.standard);
      expect(PosterLook.current, PosterLook.standard);
      expect(prefs.wideCards, isFalse);
      prefs.setPosterLook(const PosterLook(showTitles: false));

      await storage.setActiveViewerId(AppConstants.mainViewerId);
      prefs.reloadPaletteForViewer();
      expect(prefs.posterLook.sizePercent, 130);
      expect(prefs.posterLook.showTitles, isTrue);
      expect(prefs.wideCards, isTrue);
    });

    test('Wide cards (once one device switch) is copied to every profile',
        () async {
      final (storage, prefs) = await start({
        AppConstants.keyViewerProfiles: profiles(['wife', 'kid']),
        AppConstants.keyWideCards: true,
        // The kid's own value was already set: kept.
        scoped(AppConstants.keyWideCards, 'kid'): false,
      });
      expect(prefs.wideCards, isTrue);
      await storage.setActiveViewerId('wife');
      prefs.reloadPaletteForViewer();
      expect(prefs.wideCards, isTrue);
      await storage.setActiveViewerId('kid');
      prefs.reloadPaletteForViewer();
      expect(prefs.wideCards, isFalse);
      // Once: a later device value doesn't flow to profiles again.
      final again = await SharedPreferences.getInstance();
      expect(again.getBool(AppConstants.keyWideCardsMigrated), isTrue);
    });

    test('a new profile copied from Main takes its posters', () {
      final options = {ProfileCopy.home};
      expect(copyMainKey(AppConstants.keyPosterLook, options), isTrue);
      expect(copyMainKey(AppConstants.keyWideCards, options), isTrue);
    });
  });
}

/// A 1080p view: 140 % fits (a 540-high one draws at most 120 %).
void _bigScreen(WidgetTester tester) {
  tester.view.physicalSize = const Size(1920, 1080);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Widget _card({int key = 1, PosterLook? look, bool wide = false}) => MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: PosterCard(
            key: ValueKey(key),
            title: 'Dune',
            imageUrl: null,
            look: look,
            wideStyle: wide,
            cardWidth: wide ? PosterCard.wideStyleWidth : null,
            cardPosterHeight: wide ? PosterCard.wideStylePosterHeight : null,
            onTap: () {},
            onFocusGained: () {},
          ),
        ),
      ),
    );

BorderRadiusGeometry? _radius(WidgetTester tester) => tester
    .widget<InkWell>(find.descendant(
        of: find.byType(PosterCard), matching: find.byType(InkWell)))
    .borderRadius;
