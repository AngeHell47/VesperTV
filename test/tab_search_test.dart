// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/m3u_group.dart';
import 'package:nox_iptv/models/xtream_series.dart';
import 'package:nox_iptv/screens/movie_detail_screen.dart';
import 'package:nox_iptv/screens/search_screen.dart';
import 'package:nox_iptv/screens/tv_home_screen.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/archive_service.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/playback_service.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/services/viewer_profile_service.dart';
import 'package:nox_iptv/utils/constants.dart';
import 'package:nox_iptv/utils/route_observer.dart';
import 'package:nox_iptv/widgets/poster_card.dart';
import 'package:nox_iptv/widgets/tv_text_field_gate.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// Movies' / TV Shows' own search (owner, 2026-12-12, with a photo of the
/// Movies tab: "a little magnifier sitting at the top right of the groups
/// for a quick search into movies or series ... Currently the only way to
/// search a movie or series through IPTV is from the global search").

final _live = Channel(
    id: 'p::live1',
    rawId: 'live1',
    playlistId: 'p',
    name: 'Action live',
    group: 'Sports',
    url: 'http://host/live/u/pw/1.ts');
final _movie = Channel(
    id: 'p::xt_vod_1',
    rawId: 'xt_vod_1',
    playlistId: 'p',
    name: 'Action movie',
    group: 'Action',
    onDemand: true,
    url: 'http://host/movie/u/pw/1.mkv');
final _showItem = Channel(
    id: 'p::show1',
    rawId: 'show1',
    playlistId: 'p',
    name: 'Action show',
    group: 'Drama',
    onDemand: true,
    url: 'http://host/series/u/pw/1.mkv');
final _show = XtreamSeries(
    seriesId: 7, playlistId: 'p', name: 'Action show', categoryId: '3');

class _Playlist extends PlaylistManager {
  _Playlist(StorageService storage) : super(storage, CatalogDatabase());

  @override
  List<Channel> get channels => [_live];
  @override
  List<M3uGroup> get tvGroups => [
        M3uGroup(title: 'Sports', playlistId: 'p', channels: [_live])
      ];
  @override
  List<M3uGroup> get vodGroups => [
        M3uGroup(title: 'Action', playlistId: 'p', channels: [_movie])
      ];
  @override
  List<M3uGroup> get seriesGroups =>
      [M3uGroup(title: 'Drama', playlistId: 'p', channels: const [])];
  @override
  List<XtreamSeries> visibleSeries(
          {String? playlistId, String? categoryName}) =>
      [_show];
  @override
  Future<void> ensureCategoriesLoaded(
      String playlistId, Iterable<String> categoryNames, String tabCategory,
      {bool gentle = false}) async {}
  @override
  Future<List<Channel>> whatsNewVod({int limit = 5}) async => [_movie];
  @override
  Future<List<XtreamSeries>> whatsNewSeries({int limit = 5}) async => [_show];
  @override
  List<Channel> visibleChannels(
          {String? playlistId, String? groupTitle, required String category}) =>
      switch (category) {
        'vod' => [_movie],
        'series' => [_showItem],
        _ => [_live],
      };
  @override
  bool isPlaylistEnabled(String playlistId) => true;
  @override
  List<Channel> catchupLiveChannels() => const [];
}

class _Platform extends VideoPlayerPlatform {
  @override
  Future<void> init() async {}
  @override
  Widget buildView(int id) => const SizedBox();
  @override
  Future<void> dispose(int id) async {}
}

void main() {
  setUp(() {
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = _Platform();
    addTearDown(() => VideoPlayerPlatform.instance = previous);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMessageHandler(
        'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
        (_) async => const StandardMessageCodec().encodeMessage([null]));
    messenger.setMockMethodCallHandler(
        const MethodChannel('vespertv/stats'), (_) async => null);
  });

  group('the magnifier over the groups (TV home)', () {
    Future<void> pumpHome(WidgetTester tester,
        {required bool pill, Size size = const Size(1280, 720)}) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues(
          {AppConstants.keyShowClock: false});
      final storage = StorageService();
      await storage.init();
      final prefs = AppPreferences(storage);
      await prefs.init();
      prefs.isTelevision = true;
      prefs.guideViewMode = 'list';
      prefs.guideFullVideo = false;
      prefs.setMainTabs(pill ? 'pill' : 'column');
      final playlist = _Playlist(storage);
      final playback = PlaybackService(storage, playlist);
      final epg = EpgService(storage);
      final viewers = ViewerProfileService(storage, playlist, playback);
      await tester.pumpWidget(MultiProvider(
          providers: [
            Provider.value(value: storage),
            ChangeNotifierProvider.value(value: prefs),
            ChangeNotifierProvider<PlaylistManager>.value(value: playlist),
            ChangeNotifierProvider.value(value: playback),
            ChangeNotifierProvider<EpgService>.value(value: epg),
            ChangeNotifierProvider.value(value: viewers),
            ChangeNotifierProvider(create: (_) => ArchiveService(storage)),
          ],
          child: MaterialApp(
              navigatorObservers: [appRouteObserver],
              home: const TvHomeScreen())));
      await tester.pumpAndSettle();
      addTearDown(() async {
        await playback.stop();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 20));
        playback.dispose();
        viewers.dispose();
        playlist.dispose();
        prefs.dispose();
        epg.dispose();
        await tester.pump();
      });
    }

    Future<void> key(WidgetTester tester, LogicalKeyboardKey k) async {
      await tester.sendKeyEvent(k);
      await tester.pumpAndSettle();
    }

    String? focused() => FocusManager.instance.primaryFocus?.debugLabel;
    String scope() {
      final primary = FocusManager.instance.primaryFocus!;
      return FocusScope.of(primary.context!).debugLabel ?? '';
    }

    /// On the Movies tab, the remote on its first group (What's New).
    Future<void> onMovies(WidgetTester tester) async {
      // As a viewer picks it: the pill's On Demand > Movies, or the column's
      // Movies.
      if (find.text('On Demand').evaluate().isNotEmpty) {
        await tester.tap(find.text('On Demand'));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('Movies').last);
      await tester.pumpAndSettle();
      Focus.of(tester.element(find.text("What's New"))).requestFocus();
      await tester.pumpAndSettle();
    }

    for (final pill in [true, false]) {
      testWidgets(
          '${pill ? 'top pill' : 'left column'}: Up from the first group = '
          'the magnifier, Down back, Up again ${pill ? '= the pill' : 'stays'}',
          (tester) async {
        await pumpHome(tester, pill: pill);
        await onMovies(tester);
        expect(find.byKey(const ValueKey('tv-tab-search')), findsOneWidget);
        await key(tester, LogicalKeyboardKey.arrowUp);
        expect(focused(), 'tv-tab-search');
        await key(tester, LogicalKeyboardKey.arrowDown);
        expect(
            Focus.of(tester.element(find.text("What's New"))).hasFocus, isTrue);
        await key(tester, LogicalKeyboardKey.arrowUp);
        expect(focused(), 'tv-tab-search');
        await key(tester, LogicalKeyboardKey.arrowUp);
        if (pill) {
          expect(scope(), 'tv-tabs', reason: 'Up again = the top pill');
        } else {
          expect(focused(), 'tv-tab-search', reason: 'nothing above');
        }
        expect(tester.takeException(), isNull);
      });
    }

    // Owner on 1284: "It's not very clean. Can it be floating", then on
    // 1285: "Just have it outside of the groups column but attached to it
    // sticking out a little bit".
    for (final size in [const Size(960, 540), const Size(1280, 720)]) {
      testWidgets(
          "a tab on the column's edge at ${size.width.toInt()}: the column "
          'unchanged, nothing of it covered', (tester) async {
        await pumpHome(tester, pill: true, size: size);
        await onMovies(tester);
        final button =
            tester.getRect(find.byKey(const ValueKey('tv-tab-search')));
        final list = tester.getRect(find
            .ancestor(
                of: find.text("What's New"), matching: find.byType(ListView))
            .first);
        // Not a row of the list: What's New starts at the column's top.
        expect(
            find.descendant(
                of: find.byType(ListView),
                matching: find.byKey(const ValueKey('tv-tab-search'))),
            findsNothing);
        expect(tester.getTopLeft(find.text("What's New")).dy - list.top,
            lessThan(40));
        // Outside the column, attached to its right edge (the divider
        // between), at the top.
        expect(button.left, greaterThanOrEqualTo(list.right - 1));
        expect(button.left - list.right, lessThan(4));
        expect(button.top - list.top, lessThan(20));
        expect(button.overlaps(list.deflate(1)), isFalse);
        // The labels' own text (a row's Text fills its width).
        for (final label in ["What's New", 'Favourites']) {
          final text = tester.renderObject<RenderParagraph>(find.text(label));
          final left = tester.getTopLeft(find.text(label)).dx;
          final top = tester.getTopLeft(find.text(label)).dy;
          final ink = Rect.fromLTWH(left, top,
              text.getMaxIntrinsicWidth(double.infinity), text.size.height);
          expect(ink.overlaps(button), isFalse, reason: label);
        }
      });
    }

    // Owner on 1284: "can the search happen directly inside the movie
    // section. Not just a shortcut to the global search".
    testWidgets(
        'OK = the field in the section; typing shows this tab\'s '
        'titles in place; Down / Up; Back ends it', (tester) async {
      await pumpHome(tester, pill: true);
      await onMovies(tester);
      await key(tester, LogicalKeyboardKey.arrowUp);
      await key(tester, LogicalKeyboardKey.select);
      // No page opened: the field sits in the section, focused, no keyboard
      // until OK (a TV).
      expect(find.byType(SearchScreen), findsNothing);
      expect(find.byKey(const ValueKey('tv-tab-search-field')), findsOneWidget);
      expect(focused(), 'tv-tab-search-field');
      await key(tester, LogicalKeyboardKey.select);
      await tester.enterText(
          find.descendant(
              of: find.byKey(const ValueKey('tv-tab-search-field')),
              matching: find.byType(TextField)),
          'action');
      await tester.pump(const Duration(milliseconds: 1600));
      await tester.pumpAndSettle();
      expect(find.text('1 movies'), findsOneWidget);
      expect(find.text('Action movie'), findsWidgets);
      expect(find.text('Action live'), findsNothing,
          reason: 'live channels out');
      expect(find.text('Action show'), findsNothing, reason: 'shows out');
      // The keyboard closed: Down = the results, Up = the field.
      TvTextFieldGate.stopEditing(FocusManager.instance.primaryFocus!);
      await tester.pumpAndSettle();
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(scope(), 'tv-col2', reason: 'a result has the remote');
      expect(focused(), isNot('tv-tab-search-field'));
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(focused(), 'tv-tab-search-field');
      // Back: the search ends, the slideshow / rows back, the remote on
      // the magnifier.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tv-tab-search-field')), findsNothing);
      expect(find.text('1 movies'), findsNothing);
      expect(focused(), 'tv-tab-search');
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'TV Shows: its own titles; no match says so; a group picked '
        'ends the search', (tester) async {
      await pumpHome(tester, pill: false);
      await tester.tap(find.text('TV Shows').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('tv-tab-search')));
      await tester.pumpAndSettle();
      await key(tester, LogicalKeyboardKey.select);
      final field = find.descendant(
          of: find.byKey(const ValueKey('tv-tab-search-field')),
          matching: find.byType(TextField));
      await tester.enterText(field, 'action');
      await tester.pump(const Duration(milliseconds: 1600));
      await tester.pumpAndSettle();
      expect(find.text('1 shows'), findsOneWidget);
      expect(find.text('Action show'), findsWidgets);
      expect(find.text('Action movie'), findsNothing);
      await tester.enterText(field, 'zzzz');
      await tester.pump(const Duration(milliseconds: 1600));
      await tester.pumpAndSettle();
      expect(find.text('No shows match this search.'), findsOneWidget);
      // Left to the groups, OK on a group (What's New): the search ends.
      TvTextFieldGate.stopEditing(FocusManager.instance.primaryFocus!);
      await tester.pumpAndSettle();
      await key(tester, LogicalKeyboardKey.arrowLeft);
      expect(scope(), 'tv-col1');
      Focus.of(tester.element(find.text("What's New"))).requestFocus();
      await tester.pumpAndSettle();
      await key(tester, LogicalKeyboardKey.select);
      expect(find.byKey(const ValueKey('tv-tab-search-field')), findsNothing);
    });

    testWidgets('a result\'s page returns to the results', (tester) async {
      await pumpHome(tester, pill: true);
      await onMovies(tester);
      await tester.tap(find.byKey(const ValueKey('tv-tab-search')));
      await tester.pumpAndSettle();
      await key(tester, LogicalKeyboardKey.select);
      await tester.enterText(
          find.descendant(
              of: find.byKey(const ValueKey('tv-tab-search-field')),
              matching: find.byType(TextField)),
          'action');
      await tester.pump(const Duration(milliseconds: 1600));
      await tester.pumpAndSettle();
      // The remote: the keyboard closed, Down to the result, OK.
      TvTextFieldGate.stopEditing(FocusManager.instance.primaryFocus!);
      await tester.pumpAndSettle();
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(
          FocusManager.instance.primaryFocus!.context!
              .findAncestorWidgetOfExactType<PosterCard>()
              ?.title,
          'Action movie');
      await key(tester, LogicalKeyboardKey.select);
      expect(find.byType(MovieDetailScreen), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(MovieDetailScreen), findsNothing);
      expect(find.text('1 movies'), findsOneWidget, reason: 'still searched');
      expect(find.byKey(const ValueKey('tv-tab-search-field')), findsOneWidget);
    });

    testWidgets('not on the TV tab', (tester) async {
      await pumpHome(tester, pill: false);
      expect(find.byKey(const ValueKey('tv-tab-search')), findsNothing);
    });
  });
}
