import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/services/live_comeback.dart';
import 'package:nox_iptv/services/playback_service.dart';
import 'package:nox_iptv/utils/constants.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'catchup_back_to_now_test.dart' show CuPlaylist, CuStorage, FakePlayer;

/// LOG-8WJJ7Q (onn 4K Pro, Projectivy): the box slept for hours with a live
/// channel open; back in VesperTV the paused stream stayed frozen. Away 2 min
/// or more, the live channel now reopens at live.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('LiveComeback.reloads', () {
    test('a live channel that played, away 2 min or more', () {
      expect(
          LiveComeback.reloads(
              away: const Duration(hours: 3, minutes: 24),
              playedLive: true,
              sameChannel: true),
          isTrue);
      expect(
          LiveComeback.reloads(
              away: LiveComeback.after, playedLive: true, sameChannel: true),
          isTrue);
    });

    test('a short absence carries on; paused or another channel: nothing', () {
      expect(
          LiveComeback.reloads(
              away: const Duration(seconds: 90),
              playedLive: true,
              sameChannel: true),
          isFalse);
      expect(
          LiveComeback.reloads(
              away: const Duration(hours: 1),
              playedLive: false,
              sameChannel: true),
          isFalse);
      expect(
          LiveComeback.reloads(
              away: const Duration(hours: 1),
              playedLive: true,
              sameChannel: false),
          isFalse);
    });

    test('letsGo: a paused live player is let go, a playing one kept', () {
      expect(
          LiveComeback.letsGo(
              playedLive: true, sameChannel: true, stillPlaying: false),
          isTrue);
      // Phone picture-in-picture / background sound: still playing.
      expect(
          LiveComeback.letsGo(
              playedLive: true, sameChannel: true, stillPlaying: true),
          isFalse);
      expect(
          LiveComeback.letsGo(
              playedLive: true, sameChannel: false, stillPlaying: false),
          isFalse);
      expect(
          LiveComeback.letsGo(
              playedLive: false, sameChannel: true, stillPlaying: false),
          isFalse);
    });

    test('away labels', () {
      expect(LiveComeback.awayLabel(const Duration(seconds: 40)), '40 s');
      expect(LiveComeback.awayLabel(const Duration(minutes: 5)), '5 min');
      expect(LiveComeback.awayLabel(const Duration(hours: 2)), '2 h');
      expect(LiveComeback.awayLabel(const Duration(hours: 3, minutes: 24)),
          '3 h 24 min');
    });
  });

  group('PlaybackService.comeBack', () {
    var now = DateTime.utc(2026, 12, 3, 14, 47);
    final live = Channel(
      id: 'p::bounce.us',
      rawId: 'bounce.us',
      playlistId: 'p',
      name: 'BOUNCE TV',
      group: 'Entertainment',
      url: 'http://host:80/live/u/pw/41.ts',
    );

    late PlaybackService playback;
    late CuPlaylist playlist;
    late List<FakePlayer> players;

    late CuStorage storage;

    setUp(() async {
      // Settings > Playback > Live TV > Free the connection when you leave
      // (off by default): on for these, one test below turns it off.
      SharedPreferences.setMockInitialValues(
          {AppConstants.keyFreeConnectionAway: true});
      storage = CuStorage();
      await storage.init();
      playlist = CuPlaylist(storage);
      players = [];
      now = DateTime.utc(2026, 12, 3, 14, 47);
      final log = <String>[];
      playback = PlaybackService(storage, playlist)
        ..clock = (() => now)
        ..createController =
            (url, {closedCaptionFile, httpHeaders = const {}}) {
          final p = FakePlayer(url, log);
          players.add(p);
          return p;
        };
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMessageHandler(
          'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
          (_) async => const StandardMessageCodec().encodeMessage([null]));
      messenger.setMockMethodCallHandler(
          const MethodChannel('vespertv/stats'), (_) async => null);
    });

    tearDown(() {
      playback.dispose();
      playlist.dispose();
    });

    Future<void> settle(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
    }

    // comeBack waits 400 ms for the activity's surfaces: pump the test clock.
    Future<void> back(WidgetTester tester) async {
      final done = playback.comeBack();
      await tester.pump(const Duration(milliseconds: 500));
      await done;
    }

    void cbTest(String name, Future<void> Function(WidgetTester) body) =>
        testWidgets(name, (tester) async {
          await body(tester);
          await playback.stop();
          await tester.pump(const Duration(seconds: 20));
        });

    cbTest('back after hours: the live channel reopens at live',
        (tester) async {
      await playback.play(live);
      await settle(tester);
      final before = players.length;
      expect(players.last.value.isPlaying, isTrue);
      playback.noteHidden();
      // video_player pauses it when the app leaves the screen.
      await players.last.pause();
      now = now.add(const Duration(hours: 3, minutes: 24));
      await back(tester);
      await settle(tester);
      expect(players.length, before + 1, reason: 'a fresh player at live');
      expect(playback.controller, same(players.last));
      expect(players.last.value.isPlaying, isTrue);
    });

    cbTest('back after a minute: carries on, no reload', (tester) async {
      await playback.play(live);
      await settle(tester);
      final before = players.length;
      playback.noteHidden();
      now = now.add(const Duration(minutes: 1));
      await back(tester);
      await settle(tester);
      expect(players.length, before);
    });

    cbTest('paused by the viewer before leaving: left paused', (tester) async {
      await playback.play(live);
      await settle(tester);
      await playback.togglePlayPause();
      final before = players.length;
      playback.noteHidden();
      now = now.add(const Duration(hours: 2));
      await back(tester);
      await settle(tester);
      expect(players.length, before);
      expect(players.last.value.isPlaying, isFalse);
    });

    // HVACMike (Discord, onn 4K Pro, 2026-12-11): Home left the paused
    // player holding the provider's connection for 5-15 min.
    cbTest('2 min away paused: the player goes, back = the channel again',
        (tester) async {
      await playback.play(live);
      await settle(tester);
      final first = players.last;
      final before = players.length;
      playback.noteHidden();
      await first.pause();
      now = now.add(const Duration(minutes: 1));
      await tester.pump(const Duration(minutes: 1));
      expect(playback.controller, same(first), reason: 'not yet');
      now = now.add(const Duration(minutes: 1, seconds: 1));
      await tester.pump(const Duration(minutes: 1, seconds: 1));
      await settle(tester);
      expect(playback.controller, isNull, reason: 'player let go');
      expect(first.disposed, isTrue, reason: 'its connection closed');
      expect(playback.currentChannel?.id, live.id,
          reason: 'the channel stays the open one');
      expect(playback.isPlayingSomething, isTrue);
      expect(playback.switching, isTrue);

      now = now.add(const Duration(minutes: 30));
      await back(tester);
      await settle(tester);
      expect(players.length, before + 1, reason: 'a fresh player at live');
      expect(playback.controller, same(players.last));
      expect(players.last.value.isPlaying, isTrue);
      expect(playback.switching, isFalse);
      expect(playback.currentChannel?.id, live.id);
    });

    cbTest('switch off (the default): kept while away, back = a reload',
        (tester) async {
      await storage.setFreeConnectionAway(false);
      await playback.play(live);
      await settle(tester);
      final first = players.last;
      final before = players.length;
      playback.noteHidden();
      await first.pause();
      now = now.add(const Duration(minutes: 3));
      await tester.pump(const Duration(minutes: 3));
      await settle(tester);
      expect(playback.controller, same(first), reason: 'never let go');
      expect(first.disposed, isFalse);
      // Back after 3 min: the old reload at live, as before the switch.
      await back(tester);
      await settle(tester);
      expect(players.length, greaterThanOrEqualTo(before));
      expect(playback.controller, isNotNull);
      expect(playback.controller!.value.isPlaying, isTrue);
      expect(playback.currentChannel?.id, live.id);
    });

    cbTest('back: the viewer playing the channel meanwhile is never stopped',
        (tester) async {
      await playback.play(live);
      await settle(tester);
      playback.noteHidden();
      await players.last.pause();
      now = now.add(const Duration(minutes: 3));
      await tester.pump(const Duration(minutes: 3));
      await settle(tester);
      expect(playback.controller, isNull);

      // Each play waits on the recording popup (confirmOpen) until let go.
      final waits = <Completer<bool>>[];
      PlaybackService.confirmOpen = (_) {
        final c = Completer<bool>();
        waits.add(c);
        return c.future;
      };
      addTearDown(() => PlaybackService.confirmOpen = null);
      final back = playback.comeBack();
      await tester.pump(const Duration(milliseconds: 500));
      expect(waits, hasLength(1), reason: 'the replay asks first');
      // The viewer presses OK on the same channel in the guide.
      final viewer = playback.play(live);
      await tester.pump();
      expect(waits, hasLength(2));
      waits[0].complete(true); // the replay: overtaken, gives up
      await tester.pump();
      await back;
      expect(playback.currentChannel?.id, live.id,
          reason: "the viewer's play is not stopped");
      waits[1].complete(true);
      await viewer;
      await settle(tester);
      expect(playback.controller, same(players.last));
      expect(players.last.value.isPlaying, isTrue);
    });

    cbTest('2 min away still playing (picture-in-picture): kept',
        (tester) async {
      await playback.play(live);
      await settle(tester);
      final first = players.last;
      playback.noteHidden();
      now = now.add(const Duration(minutes: 3));
      await tester.pump(const Duration(minutes: 3));
      await settle(tester);
      expect(playback.controller, same(first));
      expect(first.disposed, isFalse);
    });

    cbTest('back before 2 min: nothing let go later', (tester) async {
      await playback.play(live);
      await settle(tester);
      final first = players.last;
      playback.noteHidden();
      await first.pause();
      now = now.add(const Duration(seconds: 30));
      await tester.pump(const Duration(seconds: 30));
      await back(tester);
      await first.play();
      await tester.pump(const Duration(minutes: 3));
      await settle(tester);
      expect(playback.controller, same(first));
      expect(first.disposed, isFalse);
    });

    cbTest('paused by the viewer before leaving: never let go',
        (tester) async {
      await playback.play(live);
      await settle(tester);
      await playback.togglePlayPause();
      final first = players.last;
      playback.noteHidden();
      now = now.add(const Duration(minutes: 10));
      await tester.pump(const Duration(minutes: 10));
      await settle(tester);
      expect(playback.controller, same(first),
          reason: 'Live pause & rewind keeps the paused copy');
    });
  });
}
