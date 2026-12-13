// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/screens/home_screen.dart';
import 'package:nox_iptv/screens/player_screen.dart';
import 'package:nox_iptv/screens/tv_home_screen.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/archive_service.dart';
import 'package:nox_iptv/services/device_memory_service.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/goal_overlay_probe.dart';
import 'package:nox_iptv/services/playback_service.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/services/tv_pip.dart';
import 'package:nox_iptv/services/viewer_profile_service.dart';
import 'package:nox_iptv/utils/constants.dart';
import 'package:nox_iptv/utils/route_observer.dart';
import 'package:nox_iptv/widgets/player_controls.dart';
import 'package:nox_iptv/widgets/tv_pip_panel.dart';
import 'package:nox_iptv/widgets/tv_top_pill.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_hdr/video_player_hdr.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'native_live_zap_test.dart' show ZapController, ZapPlaylist, ZapStorage;

/// TV PiP inside VesperTV: its tab, the preview's placeholder, the way back
/// to full screen and where PiP isn't offered.
class _Platform extends VideoPlayerPlatform {
  @override
  Future<void> init() async {}
  @override
  Widget buildView(int textureId) => const SizedBox();
  @override
  Future<void> dispose(int textureId) async {}
}

class _Controller extends ZapController {
  @override
  bool isVideoTrackSupportAvailable() => false;
  @override
  bool isAudioTrackSupportAvailable() => false;
}

class _Playlist extends ZapPlaylist {
  _Playlist(super.storage);
  bool kids = false;
  @override
  bool get activeViewerRestricted => kids;
}

final _tva = Channel(
    id: 'p::tva.ca',
    rawId: 'tva.ca',
    playlistId: 'p',
    name: 'TVA',
    group: 'Quebec',
    url: 'http://host:80/live/u/pw/41.ts');

void main() {
  late List<MethodCall> window;
  late Map<String, Object?> overlay;
  late PlaybackService playback;
  late _Controller controller;
  late _Playlist playlist;

  setUp(() {
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = _Platform();
    window = [];
    overlay = {'access': 'granted', 'canOpenSettings': true};
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMessageHandler(
        'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
        (_) async => const StandardMessageCodec().encodeMessage([null]));
    messenger.setMockMethodCallHandler(
        const MethodChannel('vespertv/stats'), (_) async => null);
    messenger.setMockMethodCallHandler(
        const MethodChannel('vespertv/floating_player'), (call) async {
      window.add(call);
      return switch (call.method) {
        'start' => 'ok',
        'move' => true,
        _ => null
      };
    });
    messenger.setMockMethodCallHandler(
        GoalOverlayProbe.channel, (_) async => overlay);
    TvPip.isAndroid = () => true;
    DeviceTypeService.television = true;
    addTearDown(() {
      VideoPlayerPlatform.instance = previous;
      TvPip.instance.debugDetach();
      TvPip.isAndroid = () => false;
      DeviceTypeService.television = false;
    });
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
  }

  Future<void> key(WidgetTester tester, LogicalKeyboardKey k) async {
    await tester.sendKeyEvent(k);
    await settle(tester);
  }

  Future<void> pump(WidgetTester tester, Widget home,
      {String tabs = 'pill', bool kids = false, bool mini = true}) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({AppConstants.keyShowClock: false});
    final storage = ZapStorage();
    await storage.init();
    final prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = true;
    prefs.guideFullVideo = false;
    prefs.setMainTabs(tabs);
    prefs.setHomeMiniPlayer(mini);
    prefs.setKeepLiveOnPages(true);
    playlist = _Playlist(storage)..kids = kids;
    controller = _Controller();
    playback = PlaybackService(storage, playlist)
      ..controller = controller
      ..currentChannel = _tva;
    final epg = EpgService(storage);
    final viewers = ViewerProfileService(storage, playlist, playback);
    TvPip.instance.attach(playback, storage);
    await tester.pumpWidget(MultiProvider(providers: [
      Provider<StorageService>.value(value: storage),
      ChangeNotifierProvider.value(value: prefs),
      ChangeNotifierProvider<PlaylistManager>.value(value: playlist),
      ChangeNotifierProvider.value(value: playback),
      ChangeNotifierProvider<EpgService>.value(value: epg),
      ChangeNotifierProvider.value(value: viewers),
      ChangeNotifierProvider(create: (_) => ArchiveService(storage)),
    ], child: MaterialApp(navigatorObservers: [appRouteObserver], home: home)));
    await settle(tester);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 20));
      TvPip.instance.debugDetach();
      playback.dispose();
      viewers.dispose();
      playlist.dispose();
      prefs.dispose();
      epg.dispose();
      await tester.pump();
    });
  }

  bool focusIn(WidgetTester tester, Finder f) {
    final at = FocusManager.instance.primaryFocus?.context;
    if (at == null) return false;
    final target = f.evaluate().firstOrNull;
    if (target == null) return false;
    var inside = false;
    target.visitAncestorElements((a) {
      if (identical(a, at)) inside = true;
      return !inside;
    });
    return inside;
  }

  for (final tabs in ['pill', 'column']) {
    final where = tabs == 'pill' ? 'top pill' : 'left column';
    final tab = find.text('PiP');

    testWidgets('$where: the PiP tab is there only while the window plays',
        (tester) async {
      await pump(tester, const TvHomeScreen(), tabs: tabs);
      expect(find.byType(TvTopPill),
          tabs == 'pill' ? findsOneWidget : findsNothing);
      expect(tab, findsNothing);
      TvPip.instance.debugFloat(controller, _tva);
      await settle(tester);
      expect(tab, findsOneWidget);
      // First: left of / above every other tab.
      final pip = tester.getCenter(tab);
      final home = tester.getCenter(find.text('Home').first);
      expect(tabs == 'pill' ? pip.dx < home.dx : pip.dy < home.dy, isTrue);

      // The remote gets onto it; the window closes: not lost.
      final toPip = tabs == 'pill'
          ? LogicalKeyboardKey.arrowLeft
          : LogicalKeyboardKey.arrowUp;
      Focus.of(tester.element(find.text('Home').first)).requestFocus();
      await settle(tester);
      await key(tester, toPip);
      expect(focusIn(tester, tab), isTrue);
      await TvPip.instance.end('test', handBack: true);
      await settle(tester);
      expect(tab, findsNothing);
      final now = FocusManager.instance.primaryFocus;
      expect(now, isNotNull);
      expect(now is FocusScopeNode, isFalse);
      expect(now!.context?.mounted, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$where: OK on the PiP tab = its menu; Close PiP, sound',
        (tester) async {
      await pump(tester, const TvHomeScreen(), tabs: tabs);
      TvPip.instance.debugFloat(controller, _tva);
      await settle(tester);
      Future<void> menu() async {
        await tester.tap(tab);
        await settle(tester);
        expect(find.text('PiP · TVA'), findsOneWidget);
        expect(focusIn(tester, find.text('Full screen')), isTrue);
      }

      await menu();
      for (final s in ['Move to another corner', 'Sound on', 'Close PiP']) {
        expect(find.text(s), findsOneWidget, reason: s);
      }
      await tester.tap(find.text('Sound on'));
      await settle(tester);
      expect(window.last.method, 'setMuted');
      expect(window.last.arguments, {'muted': false});
      await menu();
      expect(find.text('Sound off'), findsOneWidget);
      await tester.tap(find.text('Close PiP'));
      await settle(tester);
      expect(window.last.method, 'stop');
      // A live channel carries on in the guide's preview.
      expect((window.last.arguments as Map)['handBack'], isTrue);
      expect(TvPip.instance.isActive, isFalse);
      expect(playback.controller, same(controller));
      expect(tester.takeException(), isNull);
    });
  }

  group("Home's own top pill", () {
    final tab = find.descendant(
        of: find.byType(HomeScreen), matching: find.text('PiP'));

    Future<void> openHome(WidgetTester tester, {bool mini = true}) async {
      await pump(tester, const TvHomeScreen(), mini: mini);
      TvPip.instance.debugFloat(controller, _tva);
      await settle(tester);
      await tester.tap(find.text('Home').first);
      await settle(tester);
      await settle(tester);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(TvPip.instance.isActive, isTrue, reason: 'it keeps floating');
    }

    testWidgets('the PiP slot first, gone with the window; focus stays',
        (tester) async {
      await openHome(tester);
      expect(tab, findsOneWidget);
      final homeSlot = find.descendant(
          of: find.descendant(
              of: find.byType(HomeScreen), matching: find.byType(TvTopPill)),
          matching: find.text('Home'));
      expect(tester.getCenter(tab).dx, lessThan(tester.getCenter(homeSlot).dx));
      Focus.of(tester.element(homeSlot)).requestFocus();
      await settle(tester);
      await key(tester, LogicalKeyboardKey.arrowLeft);
      expect(focusIn(tester, tab), isTrue);
      await TvPip.instance.end('test', handBack: true);
      await settle(tester);
      expect(tab, findsNothing);
      final now = FocusManager.instance.primaryFocus;
      expect(now is FocusScopeNode, isFalse);
      expect(
          now?.context?.findAncestorWidgetOfExactType<TvTopPill>(), isNotNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets('its menu: Close PiP carries on in the mini player',
        (tester) async {
      await openHome(tester);
      await tester.tap(tab);
      await settle(tester);
      expect(find.text('PiP · TVA'), findsOneWidget);
      await tester.tap(find.text('Close PiP'));
      await settle(tester);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect((window.last.arguments as Map)['handBack'], isTrue);
      expect(playback.controller, same(controller));
      expect(tester.takeException(), isNull);
    });

    testWidgets('no mini player: Close PiP stops it, still resumable',
        (tester) async {
      await openHome(tester, mini: false);
      await tester.tap(tab);
      await settle(tester);
      await tester.tap(find.text('Close PiP'));
      await settle(tester);
      expect((window.last.arguments as Map)['handBack'], isFalse);
      expect(playback.controller, isNull, reason: 'no sound without a picture');
      expect(playback.pendingResumeChannel?.id, _tva.id);
      expect(tester.takeException(), isNull);
    });

    testWidgets('its menu: Full screen, Back to Home', (tester) async {
      await openHome(tester);
      await tester.tap(tab);
      await settle(tester);
      await key(tester, LogicalKeyboardKey.select);
      expect(find.byType(PlayerScreen), findsOneWidget);
      expect(TvPip.instance.isActive, isFalse);
      expect(playback.controller, same(controller), reason: 'no reload');
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.byType(PlayerScreen), findsNothing);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(tab, findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('Full screen in the menu: the player opens, the window closes',
      (tester) async {
    await pump(tester, const TvHomeScreen());
    TvPip.instance.debugFloat(controller, _tva);
    await settle(tester);
    await tester.tap(find.text('PiP'));
    await settle(tester);
    await key(tester, LogicalKeyboardKey.select);
    expect(find.byType(PlayerScreen), findsOneWidget);
    expect(TvPip.instance.isActive, isFalse);
    final stop = window.singleWhere((c) => c.method == 'stop');
    expect((stop.arguments as Map)['handBack'], isTrue);
    expect(playback.controller, same(controller), reason: 'no reload');
    // Back: no PiP tab, no placeholder left behind.
    expect(tester.takeException(), isNull);
    await tester.binding.handlePopRoute();
    await settle(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(PlayerScreen), findsNothing);
    expect(find.text('PiP'), findsNothing);
    expect(find.text('Playing in PiP'), findsNothing);
  });

  testWidgets('the preview: a placeholder only while its picture floats',
      (tester) async {
    await pump(
        tester,
        const Scaffold(
            body: SizedBox(
                width: 560,
                height: 315,
                child: VideoPlayerPane(showControls: false))));
    expect(find.byType(TvPipPlaceholder), findsNothing);
    TvPip.instance.debugFloat(controller, _tva);
    await settle(tester);
    expect(find.text('Playing in PiP'), findsOneWidget);
    expect(find.byType(VideoPlayerHdr), findsNothing);
    await TvPip.instance.end('test', handBack: true);
    await settle(tester);
    expect(find.byType(TvPipPlaceholder), findsNothing);
    expect(find.byType(VideoPlayerHdr), findsOneWidget);
  });

  testWidgets('full screen on another channel leaves the window to the play',
      (tester) async {
    await pump(tester, const SizedBox());
    TvPip.instance.debugFloat(controller, _tva);
    // Something else plays: the player it took isn't VesperTV's any more.
    playback.controller = _Controller();
    playback.notifyListeners();
    await settle(tester);
    expect(TvPip.instance.isActive, isFalse);
    expect((window.last.arguments as Map)['handBack'], isFalse);
  });

  group('the player offers PiP', () {
    Future<bool> offered(WidgetTester tester, {bool kids = false}) async {
      await pump(tester, PlayerScreen(channel: _tva), kids: kids);
      await key(tester, LogicalKeyboardKey.select);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(find.text('Search'), findsWidgets, reason: 'the options row');
      return find.text('PiP').evaluate().isNotEmpty;
    }

    testWidgets('on a TV box', (tester) async {
      expect(await offered(tester), isTrue);
    });
    testWidgets('also before it is allowed, when Android has its page',
        (tester) async {
      overlay = {'access': 'settings', 'canOpenSettings': true};
      expect(await offered(tester), isTrue);
    });
    testWidgets('not on a box without that page', (tester) async {
      overlay = {'access': 'unavailable', 'canOpenSettings': false};
      expect(await offered(tester), isFalse);
    });
    testWidgets('not on a kids profile', (tester) async {
      expect(await offered(tester, kids: true), isFalse);
    });
    testWidgets('not on a phone', (tester) async {
      DeviceTypeService.television = false;
      expect(await offered(tester), isFalse);
    });
    testWidgets('not on Apple or a computer', (tester) async {
      TvPip.isAndroid = () => false;
      expect(await offered(tester), isFalse);
    });

    testWidgets('not for a trailer or a channel without a picture',
        (tester) async {
      await pump(tester, const SizedBox());
      final pip = TvPip.instance;
      expect(pip.offers(_tva, controller, restricted: false), isTrue);
      expect(
          pip.offers(
              Channel.trailer(title: 'T', url: 'https://cdn.example/t.mp4'),
              controller,
              restricted: false),
          isFalse);
      controller.value = controller.value.copyWith(size: Size.zero);
      expect(pip.offers(_tva, controller, restricted: false), isFalse);
    });
  });
}
