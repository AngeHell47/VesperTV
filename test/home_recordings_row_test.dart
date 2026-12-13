import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/screens/home_screen.dart';
import 'package:nox_iptv/screens/walkthrough/steps/profile_steps.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/archive_service.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/home_rows.dart';
import 'package:nox_iptv/services/network_files.dart';
import 'package:nox_iptv/services/playback_service.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/recording_service.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/services/viewer_profile_service.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'native_live_zap_test.dart' show ZapStorage;
import 'wide_guide_back_test.dart' show GuidePlaylist;

RecordingEntry _entry(
  String id, {
  required DateTime start,
  RecState state = RecState.done,
  int bytes = 1000,
  String kind = '',
  String gameKey = '',
  String team1 = '',
  String team2 = '',
  String program = '',
}) =>
    RecordingEntry(
      id: id,
      title: team2.isEmpty ? 'Programme $id' : '$team1 vs $team2',
      league: gameKey.isEmpty ? '' : 'NHL',
      gameKey: gameKey,
      leagueId: '',
      gameStart: start,
      startAt: start,
      endAt: start.add(const Duration(hours: 2)),
      channelId: 'p::ch$id',
      channelName: 'Channel $id',
      playlistId: 'p',
      url: 'https://example.com/live/$id.ts',
      path: 'C:/nowhere/$id.ts',
      state: state,
      bytes: bytes,
      kind: kind,
      team1: team1,
      team2: team2,
      abbr1: team1.isEmpty ? '' : team1.substring(0, 3).toUpperCase(),
      abbr2: team2.isEmpty ? '' : team2.substring(0, 3).toUpperCase(),
      program: program,
    );

void main() {
  final t0 = DateTime(2026, 12, 10, 20);

  group('RecordingService.recentForHome', () {
    test('recordings only, newest first, nothing scheduled or empty', () {
      final list = RecordingService.recentForHome([
        _entry('old', start: t0),
        _entry('new', start: t0.add(const Duration(days: 1))),
        _entry('live',
            start: t0.add(const Duration(days: 2)),
            state: RecState.recording,
            bytes: 0),
        _entry('soon',
            start: t0.add(const Duration(days: 3)),
            state: RecState.scheduled,
            bytes: 0),
        _entry('wait',
            start: t0.add(const Duration(days: 3)), state: RecState.waiting),
        _entry('missed',
            start: t0.add(const Duration(hours: 1)),
            state: RecState.missed,
            bytes: 0),
        _entry('failed-empty',
            start: t0.add(const Duration(hours: 2)),
            state: RecState.failed,
            bytes: 0),
        _entry('stopped',
            start: t0.add(const Duration(hours: 3)), state: RecState.stopped),
        _entry('cut',
            start: t0.add(const Duration(hours: 4)),
            state: RecState.interrupted),
        _entry('cancelled',
            start: t0.add(const Duration(hours: 5)), state: RecState.cancelled),
        _entry('movie',
            start: t0.add(const Duration(days: 4)), kind: 'download'),
      ]);
      expect([for (final r in list) r.id],
          ['live', 'new', 'cut', 'stopped', 'old']);
    });

    test('at most 20 (or the limit given)', () {
      final many = [
        for (var i = 0; i < 30; i++)
          _entry('r$i', start: t0.add(Duration(hours: i))),
      ];
      final list = RecordingService.recentForHome(many);
      expect(list, hasLength(20));
      expect(list.first.id, 'r29');
      expect(list.last.id, 'r10');
      expect(RecordingService.recentForHome(many, limit: 3).map((r) => r.id),
          ['r29', 'r28', 'r27']);
    });

    test('entries read back from saved JSON behave the same', () {
      final saved = [
        _entry('a', start: t0),
        _entry('b',
            start: t0.add(const Duration(hours: 1)),
            state: RecState.scheduled,
            bytes: 0),
        _entry('c', start: t0.add(const Duration(hours: 2))),
      ].map((r) => RecordingEntry.fromJson(r.toJson()));
      expect(
          RecordingService.recentForHome(saved).map((r) => r.id), ['c', 'a']);
    });
  });

  group('Home with Recent recordings', () {
    late ZapStorage storage;
    late GuidePlaylist playlist;
    late PlaybackService playback;
    late AppPreferences prefs;
    late ViewerProfileService viewers;
    late EpgService epg;
    late ArchiveService archive;

    setUp(() => HomeRows.debugRecordingsHere = true);
    tearDown(() {
      HomeRows.debugRecordingsHere = null;
      RecordingService.instance.debugSetItems(const []);
    });

    Future<void> show(WidgetTester tester, Widget screen,
        {List<String>? rows, bool settle = true}) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler(
              'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
              (_) async => const StandardMessageCodec().encodeMessage([null]));
      SharedPreferences.setMockInitialValues({});
      storage = ZapStorage();
      await storage.init();
      if (rows != null) await storage.setHomeRows(rows);
      playlist = GuidePlaylist(storage);
      playback = PlaybackService(storage, playlist);
      prefs = AppPreferences(storage);
      await prefs.init();
      prefs.isTelevision = true;
      viewers = ViewerProfileService(storage, playlist, playback);
      epg = EpgService(storage);
      archive = ArchiveService(storage);
      await tester.pumpWidget(MultiProvider(providers: [
        Provider<StorageService>.value(value: storage),
        ChangeNotifierProvider<PlaylistManager>.value(value: playlist),
        ChangeNotifierProvider<PlaybackService>.value(value: playback),
        ChangeNotifierProvider<AppPreferences>.value(value: prefs),
        ChangeNotifierProvider<ViewerProfileService>.value(value: viewers),
        ChangeNotifierProvider<EpgService>.value(value: epg),
        ChangeNotifierProvider<ArchiveService>.value(value: archive),
      ], child: MaterialApp(home: screen)));
      if (settle) await tester.pumpAndSettle();
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      viewers.dispose();
      playback.dispose();
      playlist.dispose();
      epg.dispose();
      archive.dispose();
      prefs.dispose();
    }

    Finder card(String text) => find.descendant(
        of: find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_HomeCard',
            description: 'Home card'),
        matching: find.text(text));

    final game = _entry('g',
        start: t0.add(const Duration(days: 1)),
        gameKey: 'nhl:1',
        team1: 'Montreal Canadiens',
        team2: 'Toronto Maple Leafs');
    final show1 = _entry('s', start: t0, program: 'Hockey Night');
    final later = _entry('x',
        start: t0.add(const Duration(days: 5)),
        state: RecState.scheduled,
        bytes: 0,
        program: 'Not yet');

    testWidgets('off by default: no row, even with recordings', (tester) async {
      RecordingService.instance.debugSetItems([game, show1]);
      await show(tester, const HomeScreen());
      expect(find.text('Recent recordings'), findsNothing);
      expect(card('Hockey Night'), findsNothing);
      await close(tester);
    });

    testWidgets('shown: recorded ones newest first, no score, none scheduled',
        (tester) async {
      RecordingService.instance.debugSetItems([show1, later, game]);
      await show(tester, const HomeScreen(), rows: ['recordings']);
      expect(find.text('Recent recordings'), findsOneWidget);
      // Game card: both teams, the "vs", never a score.
      expect(card('Montreal Canadiens vs Toronto Maple Leafs'), findsOneWidget);
      expect(find.text('MON'), findsWidgets);
      expect(find.text('TOR'), findsWidgets);
      expect(card('Hockey Night'), findsWidgets);
      expect(card('Not yet'), findsNothing);
      final gameX = tester
          .getTopLeft(card('Montreal Canadiens vs Toronto Maple Leafs'))
          .dx;
      final showX = tester.getTopLeft(card('Hockey Night').first).dx;
      expect(gameX, lessThan(showX), reason: 'newest first');

      // Hold OK: Play first, then Delete recording.
      await tester.longPress(card('Hockey Night').first);
      await tester.pumpAndSettle();
      final inDialog = find.byType(Dialog);
      expect(find.descendant(of: inDialog, matching: find.text('Play')),
          findsOneWidget);
      final delete = find.descendant(
          of: inDialog, matching: find.text('Delete recording'));
      expect(delete, findsOneWidget);
      expect(
          tester
              .getTopLeft(
                  find.descendant(of: inDialog, matching: find.text('Play')))
              .dy,
          lessThan(tester.getTopLeft(delete).dy));
      await tester.tap(delete);
      // The file deletes are real disk calls.
      for (var n = 0; n < 5; n++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
      }
      await tester.pumpAndSettle();
      // Gone from the row and from the service.
      expect(find.byType(Dialog), findsNothing);
      expect(RecordingService.instance.items.map((r) => r.id),
          isNot(contains('s')));
      expect(card('Hockey Night'), findsNothing);
      await close(tester);
    });

    testWidgets('no recordings: no row', (tester) async {
      RecordingService.instance.debugSetItems([later]);
      await show(tester, const HomeScreen(), rows: ['recordings']);
      expect(find.text('Recent recordings'), findsNothing);
      await close(tester);
    });

    testWidgets('a recording that finishes shows up on an open Home',
        (tester) async {
      RecordingService.instance.debugSetItems([]);
      await show(tester, const HomeScreen(), rows: ['recordings']);
      expect(find.text('Recent recordings'), findsNothing);
      RecordingService.instance.debugSetItems([show1]);
      await tester.pumpAndSettle();
      expect(card('Hockey Night'), findsWidgets);
      await close(tester);
    });

    // Apple TV / iPhone (Julius, 2026-12-12; owner: "record from my Homatic
    // and watch on Apple box"): the row lists the network folder's
    // recordings, OK plays them from the share.
    group('Apple TV / iPhone: from the network folder', () {
      NetworkFile file(String name, String kind, DateTime date,
              {String? group, bool details = true}) =>
          NetworkFile(
            path: 'smb://nas/rec/$name',
            name: name,
            size: 1 << 20,
            modified: date,
            details: details
                ? {
                    'kind': kind,
                    'title': 'Show $name',
                    if (group != null) 'group': group,
                    'date': date.millisecondsSinceEpoch,
                  }
                : null,
          );

      var listed = 0;
      setUp(() async {
        RecordingService.debugNetworkBrowseOnly = true;
        // The service's one-time read, here in real time: off Windows (Linux
        // CI) the browse-only service reads its file for real, which never
        // finishes on a widget test's fake clock, and Home waits for it
        // (Tests run 49042754990: "pumpAndSettle timed out"). Windows hosts
        // skip it (no browse-only service there).
        await RecordingService.instance.init();
        RecordingService.instance.debugForgetHomeNetwork();
        listed = 0;
        RecordingService.debugNetworkFiles = () async {
          listed++;
          return (
            files: [
              file('a.ts', 'channel', t0, group: 'TSN'),
              file('b.mkv', 'game', t0.add(const Duration(days: 1)),
                  group: 'NHL'),
              file('c.mkv', 'download', t0.add(const Duration(days: 2))),
              file('hand.mkv', '', t0.add(const Duration(days: 3)),
                  details: false),
            ],
            error: null
          );
        };
      });
      tearDown(() {
        RecordingService.debugNetworkBrowseOnly = null;
        RecordingService.debugNetworkFiles = null;
        RecordingService.instance.debugForgetHomeNetwork();
        RecordingService.instance.networkFolderSet.value = false;
      });

      test('what the row lists: recordings only, newest first', () {
        final list = RecordingService.recentNetworkForHome([
          file('a.ts', 'channel', t0),
          file('b.mkv', 'game', t0.add(const Duration(days: 1))),
          file('c.mkv', 'download', t0.add(const Duration(days: 2))),
          file('d.mkv', '', t0, details: false),
        ]);
        expect(list.map((f) => f.name), ['b.mkv', 'a.ts']);
        final card = RecordingService.networkCardEntry(list.last);
        expect(card.isChannel, isTrue);
        expect(card.program, 'Show a.ts');
        expect(card.channelName, '');
      });

      test('offered only with a network folder saved', () {
        HomeRows.debugRecordingsHere = null;
        expect(RecordingService.homeFromNetwork, isTrue);
        RecordingService.instance.networkFolderSet.value = false;
        expect(HomeRows.recordingsHere, isFalse);
        RecordingService.instance.networkFolderSet.value = true;
        expect(HomeRows.recordingsHere, isTrue);
      });

      test('the share is listed at most every 2 minutes', () async {
        final service = RecordingService.instance;
        await service.networkRecentForHome(now: t0);
        await service.networkRecentForHome(
            now: t0.add(const Duration(minutes: 1)));
        expect(listed, 1);
        await service.networkRecentForHome(
            now: t0.add(const Duration(minutes: 3)));
        expect(listed, 2);
        // A share that doesn't answer keeps what was read.
        RecordingService.debugNetworkFiles =
            () async => (files: const <NetworkFile>[], error: 'timeout');
        final kept = await service.networkRecentForHome(
            now: t0.add(const Duration(minutes: 6)));
        expect(kept, hasLength(2));
      });

      test('a failed read with nothing kept is asked again next time',
          () async {
        final service = RecordingService.instance;
        var asked = 0;
        RecordingService.debugNetworkFiles = () async {
          asked++;
          return (files: const <NetworkFile>[], error: 'unreachable');
        };
        expect(await service.networkRecentForHome(now: t0), isEmpty);
        expect(
            await service.networkRecentForHome(
                now: t0.add(const Duration(seconds: 10))),
            isEmpty);
        expect(asked, 2, reason: 'not remembered as fresh');
      });

      testWidgets(
          'a share that never answers: Home is done within the cap, no row',
          (tester) async {
        var asked = 0;
        RecordingService.debugNetworkFiles = () {
          asked++;
          return Completer<({List<NetworkFile> files, String? error})>().future;
        };
        // Fake time only, step by step (no pumpAndSettle: the loading
        // spinner animates until the cap ends the wait).
        await show(tester, const HomeScreen(),
            rows: ['recordings'], settle: false);
        await tester.pump();
        expect(asked, 1);
        expect(find.textContaining('Nothing here yet'), findsNothing,
            reason: 'still waiting for the share');
        await tester.pump(RecordingService.homeListCap -
            const Duration(milliseconds: 1));
        expect(find.textContaining('Nothing here yet'), findsNothing,
            reason: 'not before the cap');
        await tester.pump(const Duration(milliseconds: 1));
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(asked, 1);
        expect(find.text('Recent recordings'), findsNothing);
        // Done loading: the empty page's words, not the spinner.
        expect(find.textContaining('Nothing here yet'), findsOneWidget);
        await close(tester);
      });

      testWidgets("the row: the folder's recordings, Play (no delete)",
          (tester) async {
        await show(tester, const HomeScreen(), rows: ['recordings']);
        expect(find.text('Recent recordings'), findsOneWidget);
        expect(card('Show b.mkv'), findsWidgets);
        expect(card('Show a.ts'), findsWidgets);
        expect(card('Show c.mkv'), findsNothing, reason: 'a download');
        expect(card('hand'), findsNothing);
        expect(tester.getTopLeft(card('Show b.mkv').first).dx,
            lessThan(tester.getTopLeft(card('Show a.ts').first).dx),
            reason: 'newest first');
        await tester.longPress(card('Show a.ts').first);
        await tester.pumpAndSettle();
        final inDialog = find.byType(Dialog);
        expect(find.descendant(of: inDialog, matching: find.text('Play')),
            findsOneWidget);
        expect(
            find.descendant(
                of: inDialog, matching: find.text('Delete recording')),
            findsNothing,
            reason: 'Apple only watches the folder');
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await close(tester);
      });
    });

    testWidgets('the row editors offer it only where VesperTV records',
        (tester) async {
      await show(tester, const HomeRowsPage());
      expect(find.text('Recent recordings'), findsOneWidget);
      await close(tester);

      HomeRows.debugRecordingsHere = false;
      await show(tester, const HomeRowsPage(), rows: ['recordings']);
      expect(find.text('Recent recordings'), findsNothing);
      // The saved choice is kept for a device that records.
      expect(HomeRows.load(storage).hidden,
          isNot(contains(HomeRowKind.recordings)));
      expect(HomeRows.load(storage).visible,
          isNot(contains(HomeRowKind.recordings)));
      await close(tester);
    });
  });
}
