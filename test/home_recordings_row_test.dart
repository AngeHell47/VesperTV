import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/screens/home_screen.dart';
import 'package:nox_iptv/screens/walkthrough/steps/profile_steps.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/archive_service.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/home_rows.dart';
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
        {List<String>? rows}) async {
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
      await tester.pumpAndSettle();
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
