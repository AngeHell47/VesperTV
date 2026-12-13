import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/epg_program.dart';
import 'package:nox_iptv/models/m3u_group.dart';
import 'package:nox_iptv/screens/tv_home_screen.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/archive_service.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/guide_key.dart';
import 'package:nox_iptv/services/playback_service.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/services/viewer_profile_service.dart';
import 'package:nox_iptv/widgets/tv_top_pill.dart';
import 'package:nox_iptv/utils/constants.dart';
import 'package:nox_iptv/utils/route_observer.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// Settings > Appearance > Look > Main tabs = Top pill (owner, 2026-11-29:
/// "our left tab becomes a top pill style (similar to our bottom one on
/// phone) with all our left tab options sitting at the top"): no tabs
/// column, the pill on top; Down / Up / Back between the pill and the
/// groups; Vesper AI and Exit in its More.
final _full = Channel(
    id: 'p::full.ca',
    rawId: 'full.ca',
    playlistId: 'p',
    name: 'Full channel',
    group: 'Sports',
    url: 'http://host:80/live/u/pw/21.ts');
final _event = Channel(
    id: 'p::event.ca',
    rawId: 'event.ca',
    playlistId: 'p',
    name: 'Event channel 4K',
    group: 'Sports',
    url: 'http://host:80/live/u/pw/22.ts');

class _Playlist extends PlaylistManager {
  _Playlist(StorageService storage) : super(storage, CatalogDatabase());
  @override
  List<Channel> get channels => [_full, _event];
  @override
  List<M3uGroup> get tvGroups => [
        M3uGroup(title: 'Sports', playlistId: 'p', channels: [_full, _event])
      ];
  @override
  List<Channel> visibleChannels(
          {String? playlistId, String? groupTitle, required String category}) =>
      [_full, _event];
  @override
  bool isPlaylistEnabled(String playlistId) => true;
  @override
  List<Channel> catchupLiveChannels() => const [];
}

/// Half-hour programmes around the clock on the full channel; the event
/// channel has one game, 3 to 4 h from now.
class _Epg extends EpgService {
  _Epg(super.storage);
  final Map<String, List<EpgProgram>> _rows = {};

  @override
  List<EpgProgram> getPrograms(String channelId) =>
      _rows.putIfAbsent(channelId, () {
        final now = DateTime.now();
        final hour = DateTime(now.year, now.month, now.day, now.hour);
        if (channelId == 'event.ca') {
          return [
            EpgProgram(
                channelId: channelId,
                title: 'The big game',
                start: hour.add(const Duration(hours: 3)),
                stop: hour.add(const Duration(hours: 4))),
          ];
        }
        final base = hour.subtract(const Duration(hours: 6));
        return [
          for (var i = 0; i < 36; i++)
            EpgProgram(
                channelId: channelId,
                title: 'Show #$i',
                start: base.add(Duration(minutes: 30 * i)),
                stop: base.add(Duration(minutes: 30 * (i + 1)))),
        ];
      });
}

class _Platform extends VideoPlayerPlatform {
  @override
  Future<void> init() async {}
  @override
  Widget buildView(int id) => const SizedBox();
  @override
  Future<void> dispose(int id) async {}
}

// The On Demand tab (owner, 2026-12-08): the main tabs are Home · Search ·
// Multiview · Sports Trak · TV · On Demand · Media Hub · V-Musik · More in
// both Main tabs styles ("users prefer having TV separated to keep it easier
// and more natural. So TV its own button and On Demand for movies and
// series"). "Making sure focus doesn't get lost from up down left right":
// every remote path.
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

  late AppPreferences prefs;
  late StorageService storage;
  late ValueNotifier<int> viewerKey;
  late WidgetTester tester;

  /// A slot / row's focus node, from its label.
  FocusNode nodeOf(String label) =>
      Focus.of(tester.element(find.text(label).first));

  /// On Demand's slot / row (its own node, or the only choice's).
  FocusNode onDemandNode() => nodeOf('On Demand');

  Future<void> pumpHome(WidgetTester t,
      {String tabs = 'pill',
      bool hideMovies = false,
      bool hideShows = false,
      bool hideTv = false,
      bool hideMultiview = false,
      bool fullVideo = false,
      bool clock = false,
      List<String>? tabsOrder,
      List<String>? more,
      String initialTab = 'TV'}) async {
    tester = t;
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      AppConstants.keyShowClock: clock,
    });
    storage = StorageService();
    await storage.init();
    prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = true;
    prefs.guideViewMode = 'timeline';
    prefs.guideFullVideo = fullVideo;
    prefs.setMainTabs(tabs);
    if (hideMovies) prefs.setHideMovies(true);
    if (hideShows) prefs.setHideShows(true);
    if (hideTv) prefs.setHideLiveTv(true);
    if (hideMultiview) prefs.setHideMultiview(true);
    if (tabsOrder != null) {
      prefs.setTabLayout(tabsOrder, more ?? AppPreferences.defaultMoreTabs);
    }
    final playlist = _Playlist(storage);
    final playback = PlaybackService(storage, playlist);
    final epg = _Epg(storage);
    final viewers = ViewerProfileService(storage, playlist, playback);
    viewerKey = ValueNotifier<int>(0);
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
            // A profile switch remounts the TV home (main.dart keys it by
            // viewer).
            home: ValueListenableBuilder<int>(
                valueListenable: viewerKey,
                builder: (_, n, __) => TvHomeScreen(
                    key: ValueKey('viewer$n'), initialTab: initialTab)))));
    await tester.pumpAndSettle();
    if (initialTab == 'TV' && !hideTv) {
      await tester.tap(find.text('Sports'));
      await tester.pumpAndSettle();
    }
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 16));
    addTearDown(() async {
      await playback.stop();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 20));
      playback.dispose();
      viewers.dispose();
      playlist.dispose();
      prefs.dispose();
      epg.dispose();
      viewerKey.dispose();
      await tester.pump();
    });
  }

  Future<void> key(WidgetTester tester, LogicalKeyboardKey k) async {
    await tester.sendKeyEvent(k);
    await tester.pumpAndSettle();
  }

  Future<void> focus(FocusNode node) async {
    node.requestFocus();
    await tester.pumpAndSettle();
  }

  Future<void> back() async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  String? focused() => FocusManager.instance.primaryFocus?.debugLabel;

  String focusedScope() {
    final primary = FocusManager.instance.primaryFocus!;
    if (primary is FocusScopeNode) return 'scope:${primary.debugLabel}';
    return FocusScope.of(primary.context!).debugLabel ?? '';
  }

  bool onOnDemand() => onDemandNode().hasFocus;

  /// The pill slot [label] is lit (selected).
  bool selected(String label) => find
      .byWidgetPredicate((w) =>
          w is Semantics &&
          w.properties.label == label &&
          w.properties.selected == true)
      .evaluate()
      .isNotEmpty;

  Finder sub(String tab) => find.byKey(ValueKey('top-sub-pill-ondemand:$tab'));

  Future<void> hold(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
  }

  /// Up until [done] (the page's top edge and beyond).
  Future<void> upUntil(bool Function() done) async {
    for (var i = 0; i < 6 && !done(); i++) {
      await key(tester, LogicalKeyboardKey.arrowUp);
    }
  }

  /// A main pill slot's node by its id.
  FocusNode slot(String id) => Focus.of(tester.element(find
      .descendant(
          of: find.byKey(ValueKey('top-pill-$id')), matching: find.byType(Icon))
      .first));

  /// Hold OK, then the menu's [item].
  Future<void> holdMenu(String item) async {
    await hold(tester);
    expect(find.text(item), findsOneWidget, reason: 'menu item $item');
    await tester.tap(find.text(item));
    await tester.pumpAndSettle();
  }

  double leftOf(String id) =>
      tester.getTopLeft(find.byKey(ValueKey('top-pill-$id'))).dx;

  group('top pill', () {
    testWidgets('the main tabs: TV and On Demand; no sub-pill on TV',
        (tester) async {
      await pumpHome(tester);
      for (final id in ['search', 'TV', 'ondemand', 'more']) {
        expect(find.byKey(ValueKey('top-pill-$id')), findsOneWidget,
            reason: id);
      }
      for (final id in ['Movies', 'TV Shows', 'recordings']) {
        expect(find.byKey(ValueKey('top-pill-$id')), findsNothing, reason: id);
      }
      expect(selected('TV'), isTrue);
      expect(sub('Movies'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'OK on On Demand: the default opens, the remote goes into the '
        'sub-pill, centred under it; nothing below moves', (tester) async {
      await pumpHome(tester);
      final pillHeight = tester.getSize(find.byType(TvTopPill)).height;
      await focus(onDemandNode());
      await key(tester, LogicalKeyboardKey.select);
      expect(focused(), 'tv-tab-Movies', reason: 'into the sub-pill');
      expect(selected('Movies'), isTrue, reason: 'Movies by default');
      expect(sub('TV'), findsNothing);
      expect(
          find.descendant(of: sub('TV Shows'), matching: find.text('Series')),
          findsOneWidget);
      final anchor =
          tester.getCenter(find.byKey(const ValueKey('top-pill-ondemand')));
      final subCentre = (tester.getTopLeft(sub('Movies')).dx +
              tester.getTopRight(sub('TV Shows')).dx) /
          2;
      expect((subCentre - anchor.dx).abs(), lessThan(4));
      expect(tester.getTopLeft(sub('Movies')).dy, greaterThan(anchor.dy));
      // An overlay: the pill (and so the page under it) keeps its size.
      expect(tester.getSize(find.byType(TvTopPill)).height, pillHeight);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the sub-pill shows only while the remote is in it',
        (tester) async {
      await pumpHome(tester);
      await focus(onDemandNode());
      await key(tester, LogicalKeyboardKey.select);
      expect(sub('Movies'), findsOneWidget);
      // Up: On Demand, closed.
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(onOnDemand(), isTrue);
      expect(sub('Movies'), findsNothing);
      // Down from On Demand: open again, on the current choice.
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focused(), 'tv-tab-Movies');
      expect(sub('Movies'), findsOneWidget);
      // Down from the sub-pill: the page, closed.
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focusedScope(), startsWith('tv-col'));
      expect(sub('Movies'), findsNothing);
      // Up from the page's top: On Demand's slot, still closed.
      await upUntil(() => focusedScope() == 'tv-tabs');
      expect(onOnDemand(), isTrue);
      expect(sub('Movies'), findsNothing);
      // Left / Right along the main pill from the open sub-pill's anchor:
      // a move away closes it too.
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.arrowUp);
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(sub('Movies'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('TV: Down into the page, Up and Back land on the TV slot',
        (tester) async {
      await pumpHome(tester);
      await focus(nodeOf('TV'));
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focusedScope(), 'tv-col1', reason: 'TV has no sub-pill');
      await upUntil(() => focusedScope() == 'tv-tabs');
      expect(focused(), 'tv-tab-TV', reason: 'Up from the groups');
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focusedScope(), isNot(anyOf('tv-col1', 'tv-tabs')));
      await upUntil(() => focusedScope() == 'tv-tabs');
      expect(focused(), 'tv-tab-TV', reason: 'Up from the guide');
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focusedScope(), isNot('tv-tabs'));
      for (var i = 0; i < 3 && focusedScope() != 'tv-tabs'; i++) {
        await back();
      }
      expect(focused(), 'tv-tab-TV', reason: 'Back from the groups');
      expect(tester.takeException(), isNull);
    });

    testWidgets('with Movies on screen, Down from TV / Search: the page',
        (tester) async {
      await pumpHome(tester);
      await focus(onDemandNode());
      await key(tester, LogicalKeyboardKey.select);
      for (final label in ['TV', 'Search']) {
        await focus(nodeOf(label));
        await key(tester, LogicalKeyboardKey.arrowDown);
        expect(focusedScope(), startsWith('tv-col'), reason: label);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets("Left / Right stop at both pills' ends; never wrap",
        (tester) async {
      await pumpHome(tester);
      await focus(onDemandNode());
      await key(tester, LogicalKeyboardKey.select);
      await key(tester, LogicalKeyboardKey.arrowLeft);
      expect(focused(), 'tv-tab-Movies', reason: 'the sub-pill starts');
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focused(), 'tv-tab-TV Shows');
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focused(), 'tv-tab-TV Shows', reason: 'its end');
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(onOnDemand(), isTrue);
      for (var i = 0; i < 10; i++) {
        await key(tester, LogicalKeyboardKey.arrowRight);
      }
      expect(slot('more').hasFocus, isTrue);
      for (var i = 0; i < 12; i++) {
        await key(tester, LogicalKeyboardKey.arrowLeft);
      }
      expect(focused(), 'tv-tab-Home', reason: 'the main pill starts at Home');
      expect(tester.takeException(), isNull);
    });

    testWidgets('OK on Series opens it and stays; the page never moves',
        (tester) async {
      await pumpHome(tester);
      await focus(onDemandNode());
      await key(tester, LogicalKeyboardKey.select);
      double pageTop() => tester.getTopLeft(find.byType(PageStorage).last).dy;
      final moviesTop = pageTop();
      await key(tester, LogicalKeyboardKey.arrowRight);
      await key(tester, LogicalKeyboardKey.select);
      expect(focused(), 'tv-tab-TV Shows');
      expect(selected('Series'), isTrue);
      expect(pageTop(), moviesTop, reason: 'Movies <-> Series: no shift');
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focusedScope(), startsWith('tv-col'));
      expect(pageTop(), moviesTop, reason: 'the sub-pill closing');
      expect(tester.takeException(), isNull);
    });

    testWidgets('Back: content -> groups -> On Demand; Back on the sub-pill',
        (tester) async {
      await pumpHome(tester);
      await focus(onDemandNode());
      await key(tester, LogicalKeyboardKey.select);
      await back();
      expect(onOnDemand(), isTrue, reason: 'Back on the sub-pill');
      expect(sub('Movies'), findsNothing);
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focusedScope(), startsWith('tv-col'));
      await key(tester, LogicalKeyboardKey.arrowRight);
      if (focusedScope() != 'tv-col1') await back();
      expect(focusedScope(), 'tv-col1');
      await back();
      expect(onOnDemand(), isTrue, reason: 'Back from the groups');
      expect(tester.takeException(), isNull);
    });

    testWidgets('slides away: Down folds it, Up brings On Demand back',
        (tester) async {
      await pumpHome(tester, tabs: 'pill_auto');
      await focus(onDemandNode());
      await key(tester, LogicalKeyboardKey.select);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focusedScope(), startsWith('tv-col'));
      await upUntil(() => focusedScope() == 'tv-tabs');
      expect(onOnDemand(), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Search and More closed again: the remote is where it was',
        (tester) async {
      await pumpHome(tester);
      for (final id in ['search', 'more']) {
        await focus(slot(id));
        await key(tester, LogicalKeyboardKey.select);
        await back();
        expect(slot(id).hasFocus, isTrue, reason: id);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('hold OK on On Demand: Open by default…', (tester) async {
      await pumpHome(tester);
      await focus(onDemandNode());
      await holdMenu('Open by default…');
      expect(find.text('Open by default'), findsOneWidget);
      await tester.tap(find.text('Series').last);
      await tester.pumpAndSettle();
      expect(prefs.onDemandDefault, 'TV Shows');
      expect(storage.getOnDemandDefault(), 'series');
      await focus(onDemandNode());
      await key(tester, LogicalKeyboardKey.select);
      expect(selected('Series'), isTrue);
      expect(focused(), 'tv-tab-TV Shows');
      expect(tester.takeException(), isNull);
    });

    testWidgets('one choice left: On Demand opens it, no sub-pill',
        (tester) async {
      await pumpHome(tester, hideShows: true);
      await focus(onDemandNode());
      expect(focused(), 'tv-tab-Movies', reason: 'On Demand takes its node');
      await key(tester, LogicalKeyboardKey.select);
      expect(selected('On Demand'), isTrue);
      expect(sub('Movies'), findsNothing);
      await hold(tester);
      expect(find.text('Open by default…'), findsNothing);
      expect(find.text('Move'), findsOneWidget);
      await back();
      await focus(onDemandNode());
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focusedScope(), startsWith('tv-col'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('Movies and Series hidden: no On Demand; TV hidden: no TV',
        (tester) async {
      await pumpHome(tester, hideMovies: true, hideShows: true);
      expect(find.byKey(const ValueKey('top-pill-ondemand')), findsNothing);
      expect(find.byKey(const ValueKey('top-pill-TV')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a profile switch on Movies: the new TV home works the same',
        (tester) async {
      await pumpHome(tester);
      await focus(onDemandNode());
      await key(tester, LogicalKeyboardKey.select);
      viewerKey.value++;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // The new TV home starts on TV: OK on On Demand opens Movies again.
      await focus(onDemandNode());
      await key(tester, LogicalKeyboardKey.select);
      expect(focused(), 'tv-tab-Movies', reason: 'the sub-pill');
      await key(tester, LogicalKeyboardKey.arrowUp);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focused(), 'tv-tab-Movies', reason: 'Down: the sub-pill');
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focusedScope(), startsWith('tv-col'));
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'Move: Left / Right swap it, ends stop, More stays last, OK '
        'saves', (tester) async {
      await pumpHome(tester);
      await focus(slot('search'));
      await holdMenu('Move');
      expect(slot('search').hasFocus, isTrue);
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(leftOf('search'), greaterThan(leftOf('multiview')));
      expect(slot('search').hasFocus, isTrue, reason: 'the remote follows it');
      await key(tester, LogicalKeyboardKey.arrowLeft);
      await key(tester, LogicalKeyboardKey.arrowLeft);
      await key(tester, LogicalKeyboardKey.arrowLeft);
      expect(leftOf('search'), lessThan(leftOf('Home')), reason: 'first');
      // Not saved until OK.
      expect(prefs.tabOrder.first, 'Home');
      await key(tester, LogicalKeyboardKey.select);
      expect(prefs.tabOrder.first, 'search');
      expect(storage.getTabOrder(), contains('"search"'));
      // Right to the end: never past More.
      await focus(slot('search'));
      await holdMenu('Move');
      for (var i = 0; i < 12; i++) {
        await key(tester, LogicalKeyboardKey.arrowRight);
      }
      expect(leftOf('search'), lessThan(leftOf('more')));
      await back();
      expect(prefs.tabOrder.last, 'search', reason: 'Back ends and saves');
      expect(tester.takeException(), isNull);
    });

    testWidgets('Move ends and saves when the remote is taken elsewhere',
        (tester) async {
      await pumpHome(tester);
      // The Guide button / a remote button / an AI app opens a section.
      await focus(slot('search'));
      await holdMenu('Move');
      await key(tester, LogicalKeyboardKey.arrowRight);
      GuideKey.openSection(
          tester.state<NavigatorState>(find.byType(Navigator)), 'movies');
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.chevron_left), findsNothing);
      expect(prefs.tabOrder.indexOf('search'),
          greaterThan(prefs.tabOrder.indexOf('multiview')));
      // A page opened over the home.
      await focus(slot('search'));
      await holdMenu('Move');
      await key(tester, LogicalKeyboardKey.arrowLeft);
      unawaited(tester
          .state<NavigatorState>(find.byType(Navigator))
          .push(MaterialPageRoute<void>(builder: (_) => const Scaffold())));
      await tester.pumpAndSettle();
      await back();
      expect(find.byIcon(Icons.chevron_left), findsNothing);
      expect(prefs.tabOrder.indexOf('search'),
          lessThan(prefs.tabOrder.indexOf('multiview')));
      expect(tester.takeException(), isNull);
    });

    testWidgets('a held OK ends a move once, with no menu', (tester) async {
      await pumpHome(tester);
      await focus(slot('search'));
      await holdMenu('Move');
      await key(tester, LogicalKeyboardKey.arrowRight);
      await hold(tester);
      expect(find.byIcon(Icons.chevron_left), findsNothing);
      expect(find.text('Move to More'), findsNothing);
      expect(slot('search').hasFocus, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a tap or click elsewhere closes the sub-pill', (tester) async {
      await pumpHome(tester);
      await tester.tap(find.byKey(const ValueKey('top-pill-ondemand')));
      await tester.pumpAndSettle();
      expect(sub('Movies'), findsOneWidget);
      // A choice itself is still tappable.
      await tester.tap(sub('TV Shows'));
      await tester.pumpAndSettle();
      expect(selected('Series'), isTrue);
      expect(sub('Movies'), findsOneWidget);
      await tester.tapAt(const Offset(1200, 700));
      await tester.pumpAndSettle();
      expect(sub('Movies'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('opening On Demand builds no main slot again', (tester) async {
      await pumpHome(tester);
      Element slotElement() =>
          tester.element(find.byKey(const ValueKey('top-pill-ondemand')));
      final before = slotElement();
      await focus(onDemandNode());
      await key(tester, LogicalKeyboardKey.select);
      expect(identical(slotElement(), before), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Move skips a hidden tab, which keeps its place',
        (tester) async {
      await pumpHome(tester, hideMultiview: true);
      await focus(slot('search'));
      await holdMenu('Move');
      await key(tester, LogicalKeyboardKey.arrowRight);
      await key(tester, LogicalKeyboardKey.select);
      expect(prefs.tabOrder.take(4).toList(),
          ['Home', 'sports', 'multiview', 'search']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Move to More, then Move to tabs; Reset tab order',
        (tester) async {
      await pumpHome(tester);
      await focus(slot('multiview'));
      await holdMenu('Move to More');
      expect(find.byKey(const ValueKey('top-pill-multiview')), findsNothing);
      expect(prefs.moreTabs, contains('multiview'));
      expect(slot('sports').hasFocus, isTrue, reason: 'the tab beside it');
      // In More, right after Settings.
      await focus(slot('more'));
      await key(tester, LogicalKeyboardKey.select);
      final settingsY = tester.getTopLeft(find.text('Settings')).dy;
      final multiviewY = tester.getTopLeft(find.text('Multiview')).dy;
      expect(multiviewY, greaterThan(settingsY));
      expect(tester.getTopLeft(find.text('Update Content')).dy,
          greaterThan(multiviewY));
      // Hold on it in More: Move to tabs (back before More, the remote on
      // it, the menu closed).
      Focus.of(tester.element(find.text('Multiview'))).requestFocus();
      await tester.pumpAndSettle();
      await holdMenu('Move to tabs');
      expect(find.text('Update Content'), findsNothing, reason: 'closed');
      expect(prefs.tabOrder.last, 'multiview');
      expect(leftOf('multiview'), greaterThan(leftOf('ondemand')));
      expect(slot('multiview').hasFocus, isTrue);
      // Reset tab order: the default again.
      await holdMenu('Reset tab order');
      expect(prefs.tabLayoutIsDefault, isTrue);
      expect(leftOf('multiview'), lessThan(leftOf('sports')));
      expect(tester.takeException(), isNull);
    });

    testWidgets('the last two tabs never go to More', (tester) async {
      await pumpHome(tester, tabsOrder: [
        'TV',
        'ondemand'
      ], more: [
        'Home',
        'search',
        'multiview',
        'sports',
        'hub',
        'music',
        'recordings'
      ]);
      await focus(nodeOf('TV'));
      await hold(tester);
      expect(find.text('Move to More'), findsNothing);
      expect(find.text('Move'), findsOneWidget);
      expect(find.text('Reset tab order'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('Up from the top of the page: one press', () {
    for (final tabs in ['pill', 'pill_auto']) {
      testWidgets('$tabs, TV: Up from the top group row = the TV slot',
          (tester) async {
        await pumpHome(tester, tabs: tabs);
        await focus(nodeOf('TV'));
        await key(tester, LogicalKeyboardKey.arrowDown);
        expect(focusedScope(), 'tv-col1');
        await key(tester, LogicalKeyboardKey.arrowUp);
        expect(focused(), 'tv-tab-TV');
        // From the guide, Left to the groups, Up: the same.
        await key(tester, LogicalKeyboardKey.arrowDown);
        await key(tester, LogicalKeyboardKey.arrowRight);
        await key(tester, LogicalKeyboardKey.arrowLeft);
        expect(focusedScope(), 'tv-col1');
        await key(tester, LogicalKeyboardKey.arrowUp);
        expect(focused(), 'tv-tab-TV');
        expect(tester.takeException(), isNull);
      });

      testWidgets(
          '$tabs after the left column (its Sort groups button was built): '
          'Up from the top group row = the TV slot', (tester) async {
        // Owner, 1244: "Up from the top groups doesn't go back to the top
        // pill". The column's Sort groups button had been built; its node
        // kept its context after the switch, and the groups' Up handler
        // sent Up to it (nothing moved).
        await pumpHome(tester, tabs: 'column');
        await focus(nodeOf('TV'));
        await key(tester, LogicalKeyboardKey.arrowRight);
        expect(focusedScope(), 'tv-col1');
        prefs.setMainTabs(tabs);
        await tester.pumpAndSettle();
        await focus(nodeOf('TV'));
        await key(tester, LogicalKeyboardKey.arrowDown);
        expect(focusedScope(), 'tv-col1');
        await key(tester, LogicalKeyboardKey.arrowUp);
        expect(focused(), 'tv-tab-TV');
        expect(tester.takeException(), isNull);
      });

      // Movies' own search is a magnifier beside the first category (owner,
      // 2026-12-13: Right reaches it, Up no longer does).
      testWidgets(
          '$tabs, Movies: Up from the first category or its magnifier = '
          'On Demand', (tester) async {
        await pumpHome(tester, tabs: tabs);
        await focus(onDemandNode());
        await key(tester, LogicalKeyboardKey.select);
        await key(tester, LogicalKeyboardKey.arrowDown);
        expect(focusedScope(), 'tv-col1');
        await key(tester, LogicalKeyboardKey.arrowUp);
        expect(onOnDemand(), isTrue);
        await key(tester, LogicalKeyboardKey.arrowDown);
        await key(tester, LogicalKeyboardKey.arrowDown);
        expect(focusedScope(), 'tv-col1');
        await key(tester, LogicalKeyboardKey.arrowRight);
        expect(focused(), 'tv-tab-search');
        await key(tester, LogicalKeyboardKey.arrowUp);
        expect(onOnDemand(), isTrue);
        expect(tester.takeException(), isNull);
      });
    }
  });

  testWidgets(
      'left column, TV: Left from the groups = the TV row; Up from '
      'the top group row = Sort groups', (tester) async {
    await pumpHome(tester, tabs: 'column');
    await focus(nodeOf('TV'));
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focusedScope(), 'tv-col1');
    await key(tester, LogicalKeyboardKey.arrowLeft);
    expect(focused(), 'tv-tab-TV');
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.arrowUp);
    expect(focused(), 'group-sort', reason: 'the button over the groups');
    expect(tester.takeException(), isNull);
  });

  // The tabs column is 1.0.75's again (owner, 2026-12-10: "users are mixed
  // up between our new On Demand ... the left tab layout in its original
  // form ... Keeping the top pill layout as it is", then "Keep the
  // reordering"): every option its own row, no On Demand, no More; hold OK
  // = Move / Reset tab order, its own order apart from the pill's.
  group('left column (classic)', () {
    bool rowSelected(String label) => find
        .byWidgetPredicate((w) =>
            w.runtimeType.toString() == '_SelectableRow' &&
            (w as dynamic).label == label &&
            (w as dynamic).selected == true)
        .evaluate()
        .isNotEmpty;

    /// The tabs column's movable rows (their own tab nodes), top to bottom.
    List<String> tabRows() {
      final rows = find
          .byWidgetPredicate((w) =>
              w.runtimeType.toString() == '_SelectableRow' &&
              (((w as dynamic).focusNode as FocusNode?)?.debugLabel ?? '')
                  .startsWith('tv-tab-'))
          .evaluate()
          .toList();
      double top(Element e) =>
          (e.renderObject! as RenderBox).localToGlobal(Offset.zero).dy;
      rows.sort((a, b) => top(a).compareTo(top(b)));
      return [for (final e in rows) (e.widget as dynamic).label as String];
    }

    /// The lines in the tabs column.
    int columnLines() => find
        .descendant(
            of: find
                .ancestor(
                    of: find.text('Update Content'),
                    matching: find.byType(ListView))
                .first,
            matching: find.byType(Divider))
        .evaluate()
        .length;

    testWidgets("1.0.75's rows: no On Demand, no More, everything listed",
        (tester) async {
      await pumpHome(tester, tabs: 'column');
      final music = find.text('V-Musik').evaluate().isNotEmpty;
      final rows = tabRows();
      expect(rows.take(7).toList(), [
        'Home',
        'Search',
        'Multiview',
        'Sports Trak',
        'TV',
        'Movies',
        'TV Shows',
      ]);
      // Then Media Hub, V-Musik and Recordings / Downloads where the
      // platform has them.
      expect(rows.skip(7).take(music ? 2 : 1).toList(),
          ['Media Hub', if (music) 'V-Musik']);
      expect(rows.skip(music ? 9 : 8),
          everyElement(anyOf('Recordings', 'Downloads')));
      expect(find.text('On Demand'), findsNothing);
      expect(find.text('More'), findsNothing);
      expect(find.text('Update Content'), findsOneWidget);
      expect(find.text('Settings'), findsOneWidget);
      // 1.0.75's line between Sports Trak and TV.
      final sportsBottom =
          tester.getRect(find.byIcon(Icons.sports_hockey).first);
      final tvTop = tester.getRect(find.text('TV').first);
      expect(
          find.byType(Divider).evaluate().any((e) {
            final y =
                (e.renderObject! as RenderBox).localToGlobal(Offset.zero).dy;
            return y > sportsBottom.bottom - 4 && y < tvTop.top;
          }),
          isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Movies is a row: OK opens it, Left / Back come back to it',
        (tester) async {
      await pumpHome(tester, tabs: 'column');
      await focus(nodeOf('Movies'));
      await key(tester, LogicalKeyboardKey.select);
      expect(rowSelected('Movies'), isTrue);
      expect(focused(), 'tv-tab-Movies');
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focusedScope(), 'tv-col1');
      await key(tester, LogicalKeyboardKey.arrowLeft);
      expect(focused(), 'tv-tab-Movies');
      await key(tester, LogicalKeyboardKey.arrowRight);
      await back();
      expect(focused(), 'tv-tab-Movies');
      // Down: TV Shows, its own row too.
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focused(), 'tv-tab-TV Shows');
      expect(tester.takeException(), isNull);
    });

    testWidgets('hold OK: Move and Reset only; Move saves the column order',
        (tester) async {
      await pumpHome(tester, tabs: 'column');
      final pillOrder = [...prefs.tabOrder];
      final lines = columnLines();
      await focus(nodeOf('Movies'));
      await hold(tester);
      expect(find.text('Move'), findsOneWidget);
      expect(find.text('Move to More'), findsNothing);
      expect(find.text('Open by default…'), findsNothing);
      expect(find.text('Reset tab order'), findsNothing);
      await tester.tap(find.text('Move'));
      await tester.pumpAndSettle();
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(tabRows().sublist(3, 6), ['Sports Trak', 'Movies', 'TV']);
      expect(nodeOf('Movies').hasFocus, isTrue);
      await key(tester, LogicalKeyboardKey.select);
      // Movies alone moved (TV Shows stays after TV); the pill's order is
      // untouched.
      expect(prefs.columnTabOrder.sublist(3, 7),
          ['sports', 'Movies', 'TV', 'TV Shows']);
      expect(prefs.tabOrder, pillOrder);
      expect(storage.getTabOrder(), isNull);
      // A moved order: no line between the tabs any more, only the fixed
      // rows' lines.
      expect(columnLines(), lines - 1);
      // Kept after a restart.
      final again = AppPreferences(storage);
      await again.init();
      expect(again.columnTabOrder, prefs.columnTabOrder);
      again.dispose();
      // Reset tab order: 1.0.75's again.
      await focus(nodeOf('TV'));
      await holdMenu('Reset tab order');
      expect(prefs.columnTabOrderIsDefault, isTrue);
      expect(storage.getColumnTabOrder(), isNull);
      expect(columnLines(), lines);
      expect(tester.takeException(), isNull);
    });

    testWidgets("a move in the pill leaves the column's order", (tester) async {
      await pumpHome(tester);
      await focus(slot('search'));
      await holdMenu('Move');
      await key(tester, LogicalKeyboardKey.arrowRight);
      await key(tester, LogicalKeyboardKey.select);
      expect(prefs.tabOrder.indexOf('search'), 2);
      expect(prefs.columnTabOrderIsDefault, isTrue);
      expect(storage.getColumnTabOrder(), isNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Move skips a hidden row, which keeps its place',
        (tester) async {
      await pumpHome(tester, tabs: 'column', hideMultiview: true);
      await focus(nodeOf('Search'));
      await holdMenu('Move');
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.select);
      expect(prefs.columnTabOrder.take(4).toList(),
          ['Home', 'sports', 'multiview', 'search']);
      expect(tester.takeException(), isNull);
    });
  });

  for (final tab in ['Movies', 'TV Shows']) {
    testWidgets('Open on = $tab (pill): the remote starts on On Demand',
        (tester) async {
      await pumpHome(tester, initialTab: tab);
      expect(onOnDemand(), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Open on = $tab (column): the remote starts on its row',
        (tester) async {
      await pumpHome(tester, tabs: 'column', initialTab: tab);
      expect(focused(), 'tv-tab-$tab');
      expect(tester.takeException(), isNull);
    });
  }

  test("the column's order: cleaned up, per profile, apart from the pill's",
      () async {
    SharedPreferences.setMockInitialValues({});
    final storage = StorageService();
    await storage.init();
    final prefs = AppPreferences(storage);
    await prefs.init();
    expect(prefs.columnTabOrder, AppPreferences.columnTabIds);
    expect(
        AppPreferences.parseColumnTabOrder('["TV", "bogus", "TV", "Movies"]')
            .take(3)
            .toList(),
        ['TV', 'Movies', 'Home']);
    prefs.setColumnTabOrder(['TV Shows', 'Home']);
    expect(prefs.tabLayoutIsDefault, isTrue);
    await storage.setActiveViewerId('kid');
    prefs.reloadPaletteForViewer();
    expect(prefs.columnTabOrderIsDefault, isTrue);
    await storage.setActiveViewerId(AppConstants.mainViewerId);
    prefs.reloadPaletteForViewer();
    expect(
        prefs.columnTabOrder.take(3).toList(), ['TV Shows', 'Home', 'search']);
    prefs.dispose();
  });

  test('the default choice and the tab layout are per profile', () async {
    SharedPreferences.setMockInitialValues({});
    final storage = StorageService();
    await storage.init();
    final prefs = AppPreferences(storage);
    await prefs.init();
    expect(prefs.onDemandDefault, 'Movies');
    expect(prefs.tabLayoutIsDefault, isTrue);
    expect(prefs.moreTabs, ['recordings']);
    prefs.setOnDemandDefault('TV Shows');
    prefs.setTabLayout(['TV', 'search', 'ondemand'], ['Home']);
    await storage.setActiveViewerId('kid');
    prefs.reloadPaletteForViewer();
    expect(prefs.onDemandDefault, 'Movies');
    expect(prefs.tabLayoutIsDefault, isTrue);
    await storage.setActiveViewerId(AppConstants.mainViewerId);
    prefs.reloadPaletteForViewer();
    expect(prefs.onDemandDefault, 'TV Shows');
    // The ids not listed come back where the default has them.
    expect(prefs.tabOrder.take(3).toList(), ['TV', 'search', 'ondemand']);
    expect(
        prefs.tabOrder, containsAll(['multiview', 'sports', 'hub', 'music']));
    expect(prefs.moreTabs, ['Home', 'recordings']);
    prefs.resetTabLayout();
    expect(prefs.tabLayoutIsDefault, isTrue);
    expect(storage.getTabOrder(), isNull);
    prefs.setHideShows(true);
    expect(prefs.onDemandOpens, 'Movies');
    prefs.dispose();
  });

  test('a tab layout from an AI app is cleaned up', () {
    final (tabs, more) = AppPreferences.parseTabLayout(
        '{"tabs": ["TV", "bogus", "TV", "ondemand"], "more": ["TV", "hub"]}');
    expect(tabs.take(2).toList(), ['TV', 'ondemand']);
    expect(more, ['hub', 'recordings']);
    expect(tabs, isNot(contains('hub')));
    expect(tabs.toSet().length, tabs.length);
  });
}
