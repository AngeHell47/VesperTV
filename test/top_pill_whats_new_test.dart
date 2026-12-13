import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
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
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// Evilmaggot (Discord, 2026-11-30, Fire Stick + Fire Stick 4K Max): with
/// Main tabs = Top pill and Settings > Tabs > What's New on, going between
/// Live TV / Movies / TV Shows from the pill "eventually gets stuck": Down
/// from the pill no longer goes into the section. Not with What's New off.
///
/// Kal-el23 (Discord, 2026-12-05, Shield, alpha 1198, LOG-RRYWKD + video):
/// back on Movies / TV Shows while What's New loads again, Down did nothing
/// and the remote jumped to the slideshow's Play once it loaded: the Play
/// node still held the context of the slideshow built on the earlier visit
/// (Flutter never clears it), so it looked built, and Flutter keeps a focus
/// request on a detached node until the node is attached again.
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
final _movie2 = Channel(
    id: 'p::xt_vod_2',
    rawId: 'xt_vod_2',
    playlistId: 'p',
    name: 'Another movie',
    group: 'Comedy',
    onDemand: true,
    url: 'http://host:80/movie/u/pw/2.mkv');
final _show =
    XtreamSeries(seriesId: 7, playlistId: 'p', name: 'A show', categoryId: '3');

class _Playlist extends PlaylistManager {
  _Playlist(StorageService storage,
      {this.newShows = true,
      this.whatsNewDelay = Duration.zero,
      this.twoMovieRows = false})
      : super(storage, CatalogDatabase());
  final bool newShows;

  /// Movies with two categories (two poster rows to move between).
  final bool twoMovieRows;

  /// How long What's New takes to load (a real provider: seconds).
  final Duration whatsNewDelay;
  @override
  List<Channel> get channels => [_live];
  @override
  List<M3uGroup> get tvGroups => [
        M3uGroup(title: 'Sports', playlistId: 'p', channels: [_live])
      ];
  @override
  List<M3uGroup> get vodGroups => [
        M3uGroup(title: 'Action', playlistId: 'p', channels: [_movie]),
        if (twoMovieRows)
          M3uGroup(title: 'Comedy', playlistId: 'p', channels: [_movie2]),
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
  Future<List<Channel>> whatsNewVod({int limit = 5}) async {
    if (whatsNewDelay > Duration.zero) {
      await Future<void>.delayed(whatsNewDelay);
    }
    return [_movie];
  }

  @override
  Future<List<XtreamSeries>> whatsNewSeries({int limit = 5}) async {
    if (whatsNewDelay > Duration.zero) {
      await Future<void>.delayed(whatsNewDelay);
    }
    return newShows ? [_show] : const [];
  }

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

  Future<void> pumpHome(WidgetTester tester,
      {required bool whatsNew,
      bool newShows = true,
      bool twoMovieRows = false,
      Duration whatsNewDelay = Duration.zero}) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      AppConstants.keyShowClock: false,
    });
    final storage = StorageService();
    await storage.init();
    final prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = true;
    prefs.guideViewMode = 'list';
    prefs.guideFullVideo = false;
    prefs.setMainTabs('pill');
    prefs.setHideWhatsNew(!whatsNew);
    final playlist = _Playlist(storage,
        newShows: newShows,
        whatsNewDelay: whatsNewDelay,
        twoMovieRows: twoMovieRows);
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
    Focus.of(tester.element(find.text('TV'))).requestFocus();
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

  String focusedScope() {
    final primary = FocusManager.instance.primaryFocus!;
    if (primary is FocusScopeNode) return 'scope:${primary.debugLabel}';
    return FocusScope.of(primary.context!).debugLabel ?? '';
  }

  bool inPill() => focusedScope() == 'tv-tabs';

  /// OK on a tab, picked like the remote: TV is a main pill slot; Movies /
  /// Series are On Demand's choices (OK on On Demand opens its sub-pill
  /// with the remote in it, then Left / Right).
  Future<void> pickTab(WidgetTester tester, String tab) async {
    expect(inPill(), isTrue);
    FocusNode nodeOf(String label) =>
        Focus.of(tester.element(find.text(label).first));
    Future<void> along(FocusNode target) async {
      for (var i = 0; i < 12 && !target.hasFocus; i++) {
        await key(tester, LogicalKeyboardKey.arrowRight);
      }
      for (var i = 0; i < 12 && !target.hasFocus; i++) {
        await key(tester, LogicalKeyboardKey.arrowLeft);
      }
    }

    // On the sub-pill: Up to the main pill first.
    if (const {'tv-tab-Movies', 'tv-tab-TV Shows'}
        .contains(FocusManager.instance.primaryFocus?.debugLabel)) {
      await key(tester, LogicalKeyboardKey.arrowUp);
    }
    final label = tab == 'TV Shows' ? 'Series' : tab;
    if (tab != 'TV') {
      await along(nodeOf('On Demand'));
      expect(nodeOf('On Demand').hasFocus, isTrue);
      // OK: the remote goes into its sub-pill (opened on the section on
      // screen, else the default).
      await key(tester, LogicalKeyboardKey.select);
      expect(inPill(), isTrue, reason: 'OK on On Demand: the sub-pill');
    }
    final target = nodeOf(label);
    await along(target);
    expect(target.hasFocus, isTrue, reason: 'pill slot $tab');
    await key(tester, LogicalKeyboardKey.select);
    expect(inPill(), isTrue);
  }

  /// Up until the pill (the content / groups' top edge).
  Future<void> upToPill(WidgetTester tester) async {
    for (var i = 0; i < 6 && !inPill(); i++) {
      await key(tester, LogicalKeyboardKey.arrowUp);
    }
    expect(inPill(), isTrue);
  }

  for (final whatsNew in [true, false]) {
    testWidgets(
        'top pill, What\'s New ${whatsNew ? 'on' : 'off'}: Down from the '
        'pill always enters the section', (tester) async {
      await pumpHome(tester, whatsNew: whatsNew);
      // Live TV: the groups, then Back = the pill.
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focusedScope(), 'tv-col1');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(inPill(), isTrue);

      for (final tab in ['Movies', 'TV Shows', 'TV', 'TV Shows', 'Movies']) {
        await pickTab(tester, tab);
        await key(tester, LogicalKeyboardKey.arrowDown);
        expect(focusedScope(), isNot('tv-tabs'),
            reason: 'Down from the pill on $tab');
        expect(focusedScope(), isNot(startsWith('scope:')),
            reason: 'Down from the pill on $tab landed on a scope');
        // Into the content (Right), then Up to the pill from there: the
        // next Down remembers the content.
        if (tab != 'TV') {
          await key(tester, LogicalKeyboardKey.arrowRight);
          expect(focusedScope(), 'tv-col2', reason: 'Right on $tab');
        }
        await upToPill(tester);
        // Up lands on the tab's slot (On Demand's sub-pill closed): Down
        // opens the sub-pill first on Movies / Series, then the page.
        await key(tester, LogicalKeyboardKey.arrowDown);
        if (tab != 'TV') {
          expect(inPill(), isTrue, reason: 'Down: the sub-pill on $tab');
          await key(tester, LogicalKeyboardKey.arrowDown);
        }
        expect(focusedScope(), startsWith('tv-col'),
            reason: 'Down again on $tab');
        await upToPill(tester);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('top pill + What\'s New with no new shows: Down still enters',
      (tester) async {
    await pumpHome(tester, whatsNew: true, newShows: false);
    await pickTab(tester, 'Movies');
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focusedScope(), 'tv-col2');
    await upToPill(tester);
    await pickTab(tester, 'TV Shows');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focusedScope(), startsWith('tv-col'));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      "top pill + What's New loading again: Down enters the groups and the "
      'slideshow never takes the remote', (tester) async {
    await pumpHome(tester,
        whatsNew: true, whatsNewDelay: const Duration(seconds: 3));
    Future<void> loaded() async {
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
    }

    // Each slideshow loads and its Play is used once.
    for (final tab in ['Movies', 'TV Shows']) {
      await pickTab(tester, tab);
      await key(tester, LogicalKeyboardKey.arrowDown);
      await loaded();
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focusedScope(), 'tv-col2', reason: 'Play on $tab');
      await upToPill(tester);
    }
    // Back on Movies: its slideshow loads again (Down came from Play, so
    // the pill sends it towards the content).
    await pickTab(tester, 'Movies');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focusedScope(), 'tv-col1',
        reason: 'Down while the slideshow loads: the groups');
    final whatsNewRow = FocusManager.instance.primaryFocus;
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focusedScope(), 'tv-col1');
    expect(FocusManager.instance.primaryFocus, isNot(whatsNewRow),
        reason: 'Down moves along the groups');
    final favouritesRow = FocusManager.instance.primaryFocus;
    await loaded();
    expect(FocusManager.instance.primaryFocus, favouritesRow,
        reason: 'the loaded slideshow took the remote');
    await key(tester, LogicalKeyboardKey.arrowUp);
    expect(FocusManager.instance.primaryFocus, whatsNewRow);
    // Right still goes to its Play.
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focusedScope(), 'tv-col2');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      "What's New after browsing the rows: Up, Left and a category never leave "
      'the remote stuck on Play', (tester) async {
    // Kal-el23 (Shield, test build 1213, LOG-DP9SR9: "just can't move have
    // to close the app"): after browsing the poster rows, Up / Down on the
    // slideshow aimed at the row last used (not built while the slideshow
    // replaces the rows): nothing moved, and the request landed later.
    // Left needed two presses there.
    await pumpHome(tester, whatsNew: true, twoMovieRows: true);
    String? label() => FocusManager.instance.primaryFocus?.debugLabel;
    await pickTab(tester, 'Movies');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(label(), 'first-group-row');

    // All: the poster rows; into them and down to the second row.
    Focus.of(tester.element(find.text('All'))).requestFocus();
    await tester.pumpAndSettle();
    await key(tester, LogicalKeyboardKey.select);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focusedScope(), 'tv-col2');
    final firstRow = FocusManager.instance.primaryFocus;
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(FocusManager.instance.primaryFocus, isNot(firstRow),
        reason: 'the second row');
    expect(focusedScope(), 'tv-col2');

    // Back to the groups (Left twice on a poster row), up to What's New.
    await key(tester, LogicalKeyboardKey.arrowLeft);
    await key(tester, LogicalKeyboardKey.arrowLeft);
    expect(focusedScope(), 'tv-col1');
    _firstGroupRow(tester).requestFocus();
    await tester.pumpAndSettle();
    await key(tester, LogicalKeyboardKey.select);
    // Right on the first group = the magnifier beside it, Right again = Play.
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(label(), 'tv-tab-search');
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(label(), 'whats-new-play-movies');

    // Up: the pill (On Demand, its sub-pill closed). Down opens the
    // sub-pill, Down again: back to Play.
    await key(tester, LogicalKeyboardKey.arrowUp);
    expect(inPill(), isTrue, reason: 'Up on the slideshow');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(label(), 'tv-tab-Movies', reason: 'Down: the sub-pill');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(label(), 'whats-new-play-movies', reason: 'Down: back to Play');

    // Down: the categories, on the row under What's New (1215 did nothing
    // here: Kal-el23's LOG-CSEETN, ~40 Downs in a row).
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focusedScope(), 'tv-col1', reason: 'Down leaves the slideshow');
    expect(label(), isNot('first-group-row'),
        reason: "one row under What's New");
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focusedScope(), 'tv-col1', reason: 'Down walks the categories');

    // Back on Play, Left once: the groups.
    _firstGroupRow(tester).requestFocus();
    await tester.pumpAndSettle();
    await key(tester, LogicalKeyboardKey.select);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(label(), 'whats-new-play-movies');
    await key(tester, LogicalKeyboardKey.arrowLeft);
    expect(focusedScope(), 'tv-col1', reason: 'one Left leaves the slideshow');

    // A category from the groups: the rows come back and the remote stays
    // in the groups (no request left over from the slideshow lands).
    Focus.of(tester.element(find.text('All'))).requestFocus();
    await tester.pumpAndSettle();
    await key(tester, LogicalKeyboardKey.select);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(focusedScope(), 'tv-col1',
        reason: 'nothing pulled the remote into the rows');
    expect(tester.takeException(), isNull);
  });
}

/// The groups column's first row (What's New when it's on).
FocusNode _firstGroupRow(WidgetTester tester) =>
    Focus.of(tester.element(find.text("What's New").first));
