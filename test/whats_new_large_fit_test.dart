// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/l10n/l10n.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/m3u_group.dart';
import 'package:nox_iptv/models/xtream_series.dart';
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
import 'package:nox_iptv/widgets/detail_header.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// Movies' What's New slideshow with Interface size Large and the tabs in a
/// left column on a 960 x 540 TV: its Play / Previous / Next row ran 83 px
/// past the right edge (found 2026-12-13).
final _live = Channel(
    id: 'p::live.ca',
    rawId: 'live.ca',
    playlistId: 'p',
    name: 'Live channel',
    group: 'Sports',
    url: 'http://host:80/live/u/pw/21.ts');
final _movie = Channel(
    id: 'p::xt_vod_1',
    rawId: 'xt_vod_1',
    playlistId: 'p',
    name: 'A movie',
    group: 'Action',
    onDemand: true,
    url: 'http://host:80/movie/u/pw/1.mkv');
final _show =
    XtreamSeries(seriesId: 7, playlistId: 'p', name: 'A show', categoryId: '3');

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
        M3uGroup(title: 'Action', playlistId: 'p', channels: [_movie]),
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
      category == 'vod' ? [_movie] : [_live];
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
    final previousPlatform = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = _Platform();
    addTearDown(() => VideoPlayerPlatform.instance = previousPlatform);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMessageHandler(
        'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
        (_) async => const StandardMessageCodec().encodeMessage([null]));
    messenger.setMockMethodCallHandler(
        const MethodChannel('vespertv/stats'), (_) async => null);
  });

  Future<void> pumpMovies(WidgetTester tester,
      {required bool pill, required String uiSize}) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({AppConstants.keyShowClock: false});
    final storage = StorageService();
    await storage.init();
    final prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = true;
    prefs.guideViewMode = 'list';
    prefs.guideFullVideo = false;
    prefs.setMainTabs(pill ? 'pill' : 'column');
    prefs.setUiSize(uiSize);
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
    if (find.text(tr('On Demand')).evaluate().isNotEmpty) {
      await tester.tap(find.text(tr('On Demand')));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text(tr('Movies')).last);
    await tester.pumpAndSettle();
  }

  Finder button(IconData icon) => find.widgetWithIcon(DetailPillButton, icon);
  const icons = [
    Icons.play_arrow_rounded,
    Icons.chevron_left,
    Icons.chevron_right
  ];

  testWidgets('English with room: all three keep their words', (tester) async {
    await pumpMovies(tester, pill: true, uiSize: 'normal');
    for (final label in ['Play', 'Previous', 'Next']) {
      expect(find.widgetWithText(DetailPillButton, label), findsOneWidget);
    }
  });

  for (final language in ['en', 'de', 'el']) {
    for (final uiSize in ['compact', 'normal', 'large']) {
      for (final pill in [false, true]) {
        testWidgets(
            '$language, $uiSize, ${pill ? 'top pill' : 'left column'}: '
            "What's New's buttons stay on screen and in reach", (tester) async {
          L10n.code = language;
          addTearDown(() => L10n.code = 'en');
          await pumpMovies(tester, pill: pill, uiSize: uiSize);
          for (final icon in icons) {
            final rect = tester.getRect(button(icon));
            expect(rect.right, lessThanOrEqualTo(960), reason: '$icon');
            expect(rect.left, greaterThanOrEqualTo(0), reason: '$icon');
          }
          // Play keeps its word.
          expect(find.widgetWithText(DetailPillButton, tr('Play')),
              findsOneWidget);
          // Play, then Right = Previous, Right = Next.
          Focus.of(tester.element(find.byIcon(icons.first))).requestFocus();
          await tester.pumpAndSettle();
          for (final icon in icons.skip(1)) {
            await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
            await tester.pumpAndSettle();
            expect(Focus.of(tester.element(find.byIcon(icon))).hasFocus, isTrue,
                reason: 'Right to $icon');
          }
          expect(tester.takeException(), isNull);
        });
      }
    }
  }
}
