import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/archive_models.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/screens/archive_screen.dart';
import 'package:nox_iptv/screens/group_catalog_screen.dart';
import 'package:nox_iptv/screens/settings/poster_look_screen.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/archive_service.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/desktop_platform.dart';
import 'package:nox_iptv/utils/poster_look.dart';
import 'package:nox_iptv/utils/route_observer.dart';
import 'package:nox_iptv/widgets/poster_card.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The poster look at its smallest and largest: the remote keeps its place
/// (layout math must use the scaled sizes: a 12 px mismatch once lost the
/// selector after ~15 Rights, 1.0.31), grids follow, and the settings page
/// changes nothing until Apply.

const _source = ArchiveSource(
  manifestUrl: 'https://example.com/manifest.json',
  name: 'Look',
  catalogs: [
    ArchiveCatalog(type: ArchiveType.movie, id: 'popular', name: 'Popular')
  ],
);

class _Rows extends ArchiveService {
  _Rows(super.storage);
  final entries = [
    for (var r = 0; r < 3; r++)
      ArchiveRow(
          source: _source,
          catalog: ArchiveCatalog(
              type: ArchiveType.movie, id: 'catalog$r', name: 'Catalog $r'),
          items: [
            for (var i = 0; i < 26; i++)
              ArchiveMeta(
                  id: 'm$r-$i',
                  type: ArchiveType.movie,
                  name: 'Title $r-$i',
                  rating: '7.6',
                  year: '2026')
          ]),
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
}

class _Catalog extends CatalogDatabase {
  _Catalog(this.items);
  final List<Channel> items;

  @override
  Future<List<Channel>> getVodCategory(String playlistId, String categoryName,
          {int? limit, String? orderBy}) async =>
      items;
}

/// The focused card's drawn artwork + title (its InkWell; the card's own
/// box is stretched to the row's height).
Finder get _focusedPoster => find
    .descendant(
        of: find.byWidgetPredicate(
            (w) => w is PosterCard && (w.focusNode?.hasFocus ?? false)),
        matching: find.byType(InkWell))
    .first;

String? _focusedTitle(WidgetTester tester) {
  for (final c in tester.widgetList<PosterCard>(find.byType(PosterCard))) {
    if (c.focusNode?.hasFocus ?? false) return c.title;
  }
  return null;
}

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key,
    [int times = 1]) async {
  for (var i = 0; i < times; i++) {
    await tester.sendKeyEvent(key);
    await tester.pump();
    await tester.pump();
  }
}

void main() {
  tearDown(() => PosterLook.current = PosterLook.standard);

  const biggest = PosterLook(
      sizeStep: 8, // 150 %
      heightStep: 12, // +30 %
      spacingStep: 6);
  for (final (look, screen) in [
    (const PosterLook(sizeStep: 0, spacingStep: 6), const Size(960, 540)),
    (biggest, const Size(960, 540)),
    (biggest, const Size(1280, 720)),
  ]) {
    testWidgets(
        'Media Hub at ${look.sizePercent} % height ${look.heightPercent} % on '
        '${screen.width.round()}x${screen.height.round()}: Right x20 reaches '
        'card 20 on screen, Down / Up between rows', (tester) async {
      PosterLook.current = look;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.view.physicalSize = screen;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final storage = StorageService();
      await storage.init();
      final service = _Rows(storage);
      await tester.pumpWidget(ChangeNotifierProvider<ArchiveService>.value(
          value: service,
          child: MaterialApp(
              navigatorObservers: [appRouteObserver],
              theme: ThemeData.dark(),
              home: const ArchiveScreen())));
      await tester.pump();
      await tester.pump();
      // No cap on a TV: the hero makes room.
      expect(PosterLook.current.scale, look.sizePercent / 100);
      await _press(tester, LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      final first = _focusedTitle(tester)!;
      final row = first.substring(0, first.lastIndexOf('-') + 1);
      final start = int.parse(first.substring(row.length));
      for (var i = 1; i <= 20; i++) {
        await _press(tester, LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(_focusedTitle(tester), '$row${start + i}');
        final rect = tester.getRect(_focusedPoster);
        expect(rect.left, greaterThanOrEqualTo(-0.5), reason: 'step $i');
        expect(rect.right, lessThanOrEqualTo(screen.width + 0.5),
            reason: 'step $i');
        expect(rect.top, greaterThanOrEqualTo(-0.5), reason: 'step $i');
        expect(rect.bottom, lessThanOrEqualTo(screen.height + 0.5),
            reason: 'step $i');
      }
      final at = _focusedTitle(tester);
      await _press(tester, LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      final below = _focusedTitle(tester)!;
      expect(below.startsWith(row), isFalse);
      final belowRect = tester.getRect(_focusedPoster);
      expect(belowRect.left, greaterThanOrEqualTo(-0.5));
      expect(belowRect.right, lessThanOrEqualTo(screen.width + 0.5));
      expect(belowRect.bottom, lessThanOrEqualTo(screen.height + 0.5));
      await _press(tester, LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(_focusedTitle(tester), at);
      final upRect = tester.getRect(_focusedPoster);
      expect(upRect.top, greaterThanOrEqualTo(-0.5));
      expect(upRect.bottom, lessThanOrEqualTo(screen.height + 0.5));
      // ignore: avoid_print
      print('MEASURE hub ${screen.width.round()}x${screen.height.round()} '
          '${look.sizePercent}%/${look.heightPercent}%: card $upRect');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Expand catalog: the grid has fewer columns at a bigger size',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final columns = <int>[];
    for (final look in const [
      PosterLook(sizeStep: 0),
      PosterLook(),
      PosterLook(sizeStep: 8), // 150 %
      PosterLook(widthStep: 0), // 100 %, width -30 %
    ]) {
      SharedPreferences.setMockInitialValues({});
      final storage = StorageService();
      await storage.init();
      final prefs = AppPreferences(storage);
      await prefs.init();
      prefs.isTelevision = true;
      prefs.setPosterLook(look);
      final catalog = _Catalog([
        for (var i = 0; i < 30; i++)
          Channel(
              id: 'p::m$i',
              rawId: 'm$i',
              playlistId: 'p',
              name: 'Movie $i',
              group: 'Films',
              url: 'https://x/m$i.mkv',
              onDemand: true),
      ]);
      await tester.pumpWidget(MultiProvider(
        key: ValueKey(look),
        providers: [
          Provider.value(value: storage),
          Provider<CatalogDatabase>.value(value: catalog),
          ChangeNotifierProvider.value(value: prefs),
          ChangeNotifierProvider<PlaylistManager>(
              create: (_) => PlaylistManager(storage, catalog)),
        ],
        child: const MaterialApp(
          home: GroupCatalogScreen(
              category: 'vod', playlistId: 'p', title: 'Films'),
        ),
      ));
      await tester.pumpAndSettle();
      final top = tester.getTopLeft(find.byType(PosterCard).first).dy;
      columns.add(tester
          .widgetList<PosterCard>(find.byType(PosterCard))
          .where((c) => tester.getTopLeft(find.byWidget(c)).dy == top)
          .length);
      // Right walks the whole first line and Down lands under it.
      final firstNode =
          tester.widget<PosterCard>(find.byType(PosterCard).first).focusNode!;
      firstNode.requestFocus();
      await tester.pump();
      await _press(tester, LogicalKeyboardKey.arrowDown);
      expect(_focusedTitle(tester), 'Movie ${columns.last}');
    }
    // ignore: avoid_print
    print('MEASURE expand columns 70/100/150/w-30: $columns');
    expect(columns[0], greaterThan(columns[1]));
    expect(columns[1], greaterThan(columns[2]));
    expect(columns[3], greaterThan(columns[1]));
  });

  group('the page', () {
    Future<AppPreferences> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final storage = StorageService();
      await storage.init();
      final prefs = AppPreferences(storage);
      await prefs.init();
      prefs.isTelevision = true;
      await tester.pumpWidget(MultiProvider(
        providers: [
          Provider.value(value: storage),
          ChangeNotifierProvider.value(value: prefs),
        ],
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const PosterLookScreen())),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return prefs;
    }

    // The preview is at true size: computers' browse rows are 1.26x.
    final f = isDesktop ? 1.26 : 1.0;
    double previewWidth(WidgetTester tester) =>
        tester.getSize(find.byKey(const ValueKey('preview-Movies-0'))).width;

    testWidgets('a step changes the preview only; Apply saves it',
        (tester) async {
      final prefs = await open(tester);
      final before = previewWidth(tester);
      expect(before, closeTo(84 * f + 12, 0.01));
      // Posters (focused first) -> Card size, one step right.
      await _press(tester, LogicalKeyboardKey.arrowDown);
      await _press(tester, LogicalKeyboardKey.arrowRight);
      expect(previewWidth(tester), closeTo(84 * 1.1 * f + 12, 0.01));
      expect(prefs.posterLook, PosterLook.standard);
      expect(PosterLook.current, PosterLook.standard);
      // Up / Down never stay on a stepped row.
      await _press(tester, LogicalKeyboardKey.arrowUp);
      await _press(tester, LogicalKeyboardKey.arrowDown);
      // Card width, Card height, then Rounded corners.
      await _press(tester, LogicalKeyboardKey.arrowDown, 3);
      await _press(tester, LogicalKeyboardKey.arrowRight); // corners 14
      await tester
          .ensureVisible(find.byKey(const ValueKey('poster-look-apply')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('poster-look-apply')));
      await tester.pumpAndSettle();
      expect(prefs.posterLook.sizePercent, 110);
      expect(prefs.posterLook.radius, 14);
      expect(PosterLook.current, prefs.posterLook);
      expect(PosterCard.width, closeTo(84 * 1.1, 0.01));
      // Applied: Back leaves without asking.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(PosterLookScreen), findsNothing);
    });

    testWidgets('Back with a draft asks; Discard leaves everything',
        (tester) async {
      final prefs = await open(tester);
      // Posters: Wide, and titles off.
      await _press(tester, LogicalKeyboardKey.arrowRight);
      await _press(tester, LogicalKeyboardKey.arrowDown, 6);
      await _press(tester, LogicalKeyboardKey.select);
      expect(find.text('Movies'), findsWidgets);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Apply your changes?'), findsOneWidget);
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();
      expect(find.byType(PosterLookScreen), findsNothing);
      expect(prefs.posterLook, PosterLook.standard);
      expect(prefs.wideCards, isFalse);
    });

    testWidgets('Back with a draft, Apply in the question saves it',
        (tester) async {
      final prefs = await open(tester);
      await _press(tester, LogicalKeyboardKey.arrowRight); // Wide
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      // Apply has the remote.
      await _press(tester, LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.byType(PosterLookScreen), findsNothing);
      expect(prefs.wideCards, isTrue);
    });

    testWidgets('Reset to default puts the draft back', (tester) async {
      final prefs = await open(tester);
      prefs.setPosterLook(const PosterLook(sizeStep: 7, cornerStep: 0));
      await tester.pumpAndSettle();
      // The page read the look when it opened; reopen it.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(previewWidth(tester), closeTo(84 * 1.4 * f + 12, 0.01));
      await tester
          .ensureVisible(find.byKey(const ValueKey('poster-look-reset')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('poster-look-reset')));
      await tester.pump();
      expect(previewWidth(tester), closeTo(84 * f + 12, 0.01));
      await tester
          .ensureVisible(find.byKey(const ValueKey('poster-look-apply')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('poster-look-apply')));
      await tester.pumpAndSettle();
      expect(prefs.posterLook, PosterLook.standard);
    });
  });
}
