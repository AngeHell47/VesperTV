import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/screens/player_screen.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/held_key_swallow.dart';
import 'package:nox_iptv/services/playback_service.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/remote_buttons.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/services/subtitle_delay.dart';
import 'package:nox_iptv/services/subtitle_tracks.dart';
import 'package:nox_iptv/utils/route_observer.dart';
import 'package:nox_iptv/widgets/player_side_panel.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'native_live_zap_test.dart' show ZapController, ZapStorage, ZapPlaylist;

class _VideoPlatform extends VideoPlayerPlatform {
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

/// Remote buttons > Player arrows: the full-screen player's arrows on a
/// live channel follow the viewer's choice (owner, 2026-11-11: the side
/// drawer on Right).
void main() {
  Future<void> open(WidgetTester tester,
      {required Map<PlayerArrow, String> arrows,
      required Future<void> Function(PlaybackService playback) check,
      Map<PlayerArrow, String> holds = const {},
      bool overGuide = false,
      Widget guide = const Scaffold(body: Text('The guide'))}) async {
    final navigator = GlobalKey<NavigatorState>();
    final previousPlatform = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = _VideoPlatform();
    addTearDown(() => VideoPlayerPlatform.instance = previousPlatform);
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final storage = ZapStorage();
    await storage.init();
    final buttons = RemoteButtons.instance..attach(storage);
    await buttons.reset();
    for (final e in arrows.entries) {
      await buttons.setArrow(e.key, e.value);
    }
    for (final e in holds.entries) {
      await buttons.setArrowHold(e.key, e.value);
    }
    final prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = true;
    final playlist = ZapPlaylist(storage);
    final channel = Channel(
        id: 'p::tsn1',
        rawId: 'tsn1',
        playlistId: 'p',
        name: 'TSN 1',
        group: 'Sports',
        url: 'https://example.com/tsn1');
    final playback = PlaybackService(storage, playlist)
      ..controller = _Controller()
      ..currentChannel = channel;
    final epg = EpgService(storage);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler(
            'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
            (_) async => const StandardMessageCodec().encodeMessage([null]));
    await tester.pumpWidget(MultiProvider(
        providers: [
          Provider<StorageService>.value(value: storage),
          ChangeNotifierProvider<AppPreferences>.value(value: prefs),
          ChangeNotifierProvider<PlaylistManager>.value(value: playlist),
          ChangeNotifierProvider<PlaybackService>.value(value: playback),
          ChangeNotifierProvider<EpgService>.value(value: epg),
        ],
        child: MaterialApp(
            navigatorKey: navigator,
            navigatorObservers: [appRouteObserver],
            home: overGuide ? guide : PlayerScreen(channel: channel))));
    await tester.pumpAndSettle();
    if (overGuide) {
      unawaited(navigator.currentState!.push(MaterialPageRoute<void>(
          builder: (_) => PlayerScreen(channel: channel))));
      await tester.pumpAndSettle();
    }
    expect(buttons.player, isNotNull);
    await check(playback);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    expect(buttons.player, isNull);
    await buttons.reset();
    playback.dispose();
    playlist.dispose();
    epg.dispose();
    prefs.dispose();
    await tester.pump();
  }

  testWidgets('Right can open the side drawer', (tester) async {
    await open(tester, arrows: {PlayerArrow.right: 'panel'}, check: (_) async {
      expect(find.byType(PlayerSidePanel), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(find.byType(PlayerSidePanel), findsOneWidget);
    });
  });

  // Thefibertek, Discord 2026-12-05: "Press the right button and it open
  // Favorites group"; the owner: every arrow can have it.
  testWidgets('Right set to Favourites opens the drawer on Favourites',
      (tester) async {
    await open(tester, arrows: {PlayerArrow.right: 'favourites'},
        check: (_) async {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(find.byType(PlayerSidePanel), findsOneWidget);
      expect(
          tester
              .widget<PlayerSidePanel>(find.byType(PlayerSidePanel))
              .startOnFavourites,
          isTrue);
      expect(find.text('No favourites yet.'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(PlayerSidePanel), findsNothing);
    });
  });

  testWidgets('holding Left can open Favourites too', (tester) async {
    await open(tester,
        arrows: const {},
        holds: {PlayerArrow.left: 'favourites'}, check: (_) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 200));
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowLeft);
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(
          tester
              .widget<PlayerSidePanel>(find.byType(PlayerSidePanel))
              .startOnFavourites,
          isTrue);
    });
  });

  testWidgets('Left set to Nothing leaves the drawer closed', (tester) async {
    await open(tester, arrows: {PlayerArrow.left: 'none'}, check: (_) async {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(find.byType(PlayerSidePanel), findsNothing);
    });
  });

  testWidgets('by default Left opens the drawer', (tester) async {
    await open(tester, arrows: const {}, check: (_) async {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(find.byType(PlayerSidePanel), findsOneWidget);
      // Its own tabs, not opened on Favourites.
      expect(
          tester
              .widget<PlayerSidePanel>(find.byType(PlayerSidePanel))
              .startOnFavourites,
          isFalse);
    });
  });

  testWidgets('Left can go back to the guide, like Back', (tester) async {
    await open(tester, overGuide: true, arrows: {PlayerArrow.left: 'back'},
        check: (_) async {
      expect(find.byType(PlayerScreen), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(find.byType(PlayerScreen), findsNothing);
      expect(find.byType(PlayerSidePanel), findsNothing);
      expect(find.text('The guide'), findsOneWidget);
    });
  });

  // Owner, 2026-11-21: Left = guide, hold Left = side drawer.
  testWidgets('with a hold set, a quick Left goes back to the guide',
      (tester) async {
    await open(tester,
        overGuide: true,
        arrows: {PlayerArrow.left: 'back'},
        holds: {PlayerArrow.left: 'panel'}, check: (_) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byType(PlayerScreen), findsOneWidget,
          reason: 'nothing until the release');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(find.byType(PlayerScreen), findsNothing);
      expect(find.text('The guide'), findsOneWidget);
    });
  });

  testWidgets('holding Left opens the side drawer instead', (tester) async {
    await open(tester,
        overGuide: true,
        arrows: {PlayerArrow.left: 'back'},
        holds: {PlayerArrow.left: 'panel'}, check: (_) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 200));
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowLeft);
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(find.byType(PlayerSidePanel), findsOneWidget);
      expect(find.byType(PlayerScreen), findsOneWidget,
          reason: 'the release after a hold does not go back too');
    });
  });

  // Owner, 2026-11-30: "Hold right should open the source menu directly".
  testWidgets(
      'out of the box a held Right goes to Sources, not to Right\'s press',
      (tester) async {
    await open(tester, arrows: {PlayerArrow.right: 'panel'}, check: (_) async {
      expect(RemoteButtons.instance.arrowHold(PlayerArrow.right),
          'opt:live_sources');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 200));
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('live-source-drawer')), findsOneWidget,
          reason: 'the hold opened the Sources drawer');
      expect(find.byType(PlayerSidePanel), findsNothing,
          reason: 'not Right\'s own press as well');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Stream sources'), findsNothing);
      // A quick Right with this default hold: 'Right can open the side
      // drawer' above.
    });
  });

  // Owner, 2026-11-23: an arrow (or a held one) can press an options-row
  // tile (Sources, Audio track, Subtitles...) without opening the row.
  testWidgets('holding Right presses an options-row tile', (tester) async {
    await open(tester,
        arrows: const {},
        holds: {PlayerArrow.right: 'opt:audio_sync'}, check: (_) async {
      expect(find.byType(Dialog), findsNothing);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 200));
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsOneWidget,
          reason: 'the Audio sync tile opened its dialog');
      Navigator.of(tester.element(find.byType(Dialog))).pop();
      await tester.pumpAndSettle();
    });
  });

  // Subtitle sync (2026-12-05): its tile is there while subtitles show or the
  // title has a delay, and an arrow presses it like any other tile.
  testWidgets('holding Right presses the Subtitle sync tile', (tester) async {
    await open(tester,
        arrows: const {},
        holds: {PlayerArrow.right: 'opt:subtitle_sync'}, check: (_) async {
      final tile = find.byIcon(Icons.subtitles_outlined);
      addTearDown(() {
        SubtitleTracks.trackOn.value = const {};
        SubtitleDelay.instance.resetForTesting();
      });
      expect(tile, findsNothing, reason: 'no subtitles on, no delay');
      // Subtitles on for this player (the test controller's id).
      SubtitleTracks.trackOn.value = {55};
      await tester.pump();
      expect(tile, findsOneWidget);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 200));
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsOneWidget,
          reason: 'the Subtitle sync tile opened its dialog');
      expect(find.text('No delay'), findsOneWidget);
      expect(find.text('Saved for this channel.'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(find.text('-0.1 s · subtitles earlier'), findsOneWidget);
      Navigator.of(tester.element(find.byType(Dialog))).pop();
      await tester.pumpAndSettle();
      // The delay keeps the tile after the subtitles go off; none hides it.
      SubtitleTracks.trackOn.value = const {};
      await tester.pump();
      expect(tile, findsOneWidget);
      final context = tester.element(find.byType(PlayerScreen));
      SubtitleDelay.instance.set(context.read<StorageService>(),
          context.read<PlaybackService>().currentChannel!, 0);
      await tester.pump();
      expect(tile, findsNothing);
      await SubtitleDelay.instance.flush();
    });
  });

  // Owner, 2026-11-24: hold Left = Back to the guide, and the arrow's
  // repeats went on into the guide: hours back into catch-up by the release.
  for (final hold in [true, false]) {
    testWidgets(
        'a ${hold ? 'hold' : 'long press'} that closes the player keeps the '
        'rest of its press', (tester) async {
      final seen = <String>[];
      await open(tester,
          overGuide: true,
          guide: _LeftKeyLog(seen),
          arrows: hold ? const {} : {PlayerArrow.left: 'back'},
          holds: hold ? {PlayerArrow.left: 'back'} : const {},
          check: (_) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
        for (var i = 0; i < 15; i++) {
          await tester.pump(const Duration(milliseconds: 100));
          await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowLeft);
        }
        await tester.pumpAndSettle();
        expect(find.byType(PlayerScreen), findsNothing,
            reason: 'it went back to the guide');
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pumpAndSettle();
        expect(seen, isEmpty,
            reason: 'none of the held press reached the guide');
        expect(HeldKeySwallow.active, isFalse);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        expect(seen, ['down', 'up'], reason: 'a new press goes to the guide');
      });
    });
  }

  testWidgets('a tile the channel does not have does nothing', (tester) async {
    await open(tester, arrows: {PlayerArrow.right: 'opt:start_over'},
        check: (_) async {
      // TSN 1 here has no catch-up: no Start over tile.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(PlayerSidePanel), findsNothing);
    });
  });
}

/// Stands in for the guide: records the Left keys it gets.
class _LeftKeyLog extends StatelessWidget {
  const _LeftKeyLog(this.seen);
  final List<String> seen;

  @override
  Widget build(BuildContext context) => Scaffold(
      body: Focus(
          autofocus: true,
          onKeyEvent: (_, event) {
            if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
              seen.add(switch (event) {
                KeyDownEvent() => 'down',
                KeyRepeatEvent() => 'repeat',
                _ => 'up',
              });
            }
            return KeyEventResult.ignored;
          },
          child: const Text('The guide')));
}
