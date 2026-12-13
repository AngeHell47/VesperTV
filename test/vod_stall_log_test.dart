import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/playlist_profile.dart';
import 'package:nox_iptv/screens/settings/settings_catalog.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/archive_service.dart';
import 'package:nox_iptv/services/hub_iptv_sources.dart';
import 'package:nox_iptv/services/playback_service.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/services/vod_buffering.dart';
import 'package:nox_iptv/services/vod_stall_log.dart';
import 'package:nox_iptv/utils/constants.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Send log for movie / episode buffering (owner, 2026-11-17: 4K movies of
/// one IPTV server average up to 100 Mbit/s and viewers report buffering).
void main() {
  const movie = Duration(minutes: 92);
  const size = 67200000000; // 67.2 GB over 92 min = 97.4 Mbit/s

  Map<Object?, Object?> stats(int nowMs, int bytes,
          {int stalls = 0,
          int lastStallMs = 0,
          int lastStallPosMs = 0,
          int lastStallAheadMs = 0,
          int seekWaits = 0,
          int lastSeekWaitMs = 0,
          int underruns = 0,
          int dropped = 0,
          int loadErrors = 0,
          bool smallRam = true,
          int vodBufferMb = 0}) =>
      {
        'vodBufferMb': vodBufferMb,
        'heapMb': 512,
        'nowMs': nowMs,
        'bytes': bytes,
        'fileSizeBytes': size,
        'bufferedMs': 0,
        'stalls': stalls,
        'lastStallMs': lastStallMs,
        'lastStallPosMs': lastStallPosMs,
        'lastStallAheadMs': lastStallAheadMs,
        'seekWaits': seekWaits,
        'lastSeekWaitMs': lastSeekWaitMs,
        'underruns': underruns,
        'dropped': dropped,
        'loadErrors': loadErrors,
        'smallRam': smallRam,
      };

  test('file bitrate, then a freeze while the download was too slow', () {
    final t = VodStallTracker();
    // 50 Mbit/s = 6.25 MB/s = 31.25 MB per 5 s.
    const step = 31250000;
    final first = t.add(1, stats(0, 0), duration: movie);
    expect(first.single,
        'VodBuffer: file 97 Mbit/s average (67.2 GB, 1:32:00); buffer cap 64 MB (under 2.5 GB RAM)');
    var lines = <String>[];
    for (var i = 1; i <= 12; i++) {
      lines = t.add(
          1,
          stats(i * 5000, i * step,
              stalls: i == 12 ? 1 : 0,
              lastStallMs: 6200,
              lastStallPosMs: 41 * 60000 + 12000),
          duration: movie);
    }
    expect(lines, [
      'VodBuffer: freeze (#1, 6.2 s) at 41:12, 0.0 s buffered when it began; '
          'download 50 Mbit/s last 10 s, 50 last 60 s, file 97 '
          '-> download slower than the file: source or network',
    ]);
  });

  test('a freeze with video buffered points at the decoder, seek waits apart',
      () {
    final t = VodStallTracker();
    expect(
        t.add(1, stats(0, 0, smallRam: false, vodBufferMb: 256),
            duration: movie),
        [
          'VodBuffer: file 97 Mbit/s average (67.2 GB, 1:32:00); '
              'buffer cap 256 MB (movies, heap 512 MB)'
        ]);
    final fast = t.add(
        1,
        stats(5000, 75000000, // 120 Mbit/s
            stalls: 1,
            lastStallMs: 1500,
            lastStallPosMs: 600000,
            lastStallAheadMs: 9000,
            seekWaits: 1,
            lastSeekWaitMs: 2600),
        duration: movie);
    expect(fast, [
      'VodBuffer: freeze (#1, 1.5 s) at 10:00, 9.0 s buffered when it began; '
          'download 120 Mbit/s last 10 s, 120 last 60 s, file 97 '
          '-> froze with video buffered: decoder or audio, not the network',
      'VodBuffer: seek took 2.6 s to play; '
          'download 120 Mbit/s last 10 s, 120 last 60 s, file 97',
    ]);
  });

  test('a new player starts over; dropped frames and underruns are throttled',
      () {
    final t = VodStallTracker();
    t.add(1, stats(0, 0), duration: movie);
    expect(
        t.add(2, stats(5000, 0, dropped: 40, underruns: 2), duration: movie), [
      'VodBuffer: file 97 Mbit/s average (67.2 GB, 1:32:00); buffer cap 64 MB (under 2.5 GB RAM)',
      'VodBuffer: audio ran dry +2 (total 2); buffer 0.0 s',
      'VodBuffer: 40 frames dropped since the last check (decoder behind); buffer 0.0 s',
    ]);
    // 10 s later: too soon for another line of either kind.
    expect(
        t.add(2, stats(15000, 0, dropped: 90, underruns: 5), duration: movie),
        isEmpty);
    // 30 s after the first: the underruns since then in one line.
    expect(
        t.add(2, stats(35000, 0, dropped: 90, underruns: 6), duration: movie),
        ['VodBuffer: audio ran dry +4 (total 6); buffer 0.0 s']);
  });

  test('a summary every 5 minutes while playing', () {
    final t = VodStallTracker();
    var lines = <String>[];
    for (var i = 0; i < 60; i++) {
      lines = t.add(1, stats(i * 5000, i * 62500000), // 100 Mbit/s
          duration: movie,
          position: Duration(seconds: i * 5));
    }
    expect(lines, [
      'VodBuffer: at 4:55, download 100 Mbit/s last 10 s, 100 last 60 s, '
          'file 97, buffer 0.0 s, freezes 0, seek waits 0, dropped 0, '
          'audio ran dry 0, load errors 0',
    ]);
  });

  // Owner's Homatics, 2026-11-21: a 65 Mbit/s remux froze when its source
  // slowed for minutes; big files now read ahead onto storage.
  test('read-ahead: big files qualify, the log says how long it covers', () {
    final t = VodStallTracker();
    expect(t.fileMbps, isNull);
    final first = t.add(
        1, {...stats(0, 0), 'readAheadOn': true, 'readAheadMb': 0},
        duration: movie);
    expect(first.single, startsWith('VodBuffer: file 97 Mbit/s'));
    expect(t.fileMbps!, greaterThan(VodStallTracker.readAheadMbps));
    var lines = <String>[];
    for (var i = 1; i < 60; i++) {
      lines = t.add(
          1,
          {
            ...stats(i * 5000, i * 62500000),
            'readAheadOn': true,
            // 3840 MB of a 97.4 Mbit/s file = 5:31 of it.
            'readAheadMb': 3840,
            if (i >= 30) 'readAheadNote': 'HTTP 503, retry 1 in 1 s',
          },
          duration: movie,
          position: Duration(seconds: i * 5));
      if (i == 30) {
        expect(lines, ['VodBuffer: read-ahead HTTP 503, retry 1 in 1 s']);
      }
    }
    expect(lines, [
      'VodBuffer: at 4:55, download 100 Mbit/s last 10 s, 100 last 60 s, '
          'file 97, buffer 0.0 s + 5:31 read ahead, freezes 0, seek waits 0, '
          'dropped 0, audio ran dry 0, load errors 0',
    ]);
  });

  test('read-ahead over more connections says how many', () {
    final t = VodStallTracker();
    t.add(1, stats(0, 0), duration: movie);
    final lines = t.add(
        1,
        {
          ...stats(5000, 31250000,
              stalls: 1, lastStallMs: 4000, lastStallPosMs: 60000),
          'readAheadOn': true,
          'readAheadMb': 0,
          'readAheadConnections': 2,
          'readAheadNote': '45 Mbit/s, the file needs 97: adding connection 2',
        },
        duration: movie);
    expect(lines, [
      'VodBuffer: read-ahead 45 Mbit/s, the file needs 97: adding connection 2',
      'VodBuffer: freeze (#1, 4.0 s) at 1:00, 0.0 s buffered when it began + 0:00 '
          'read ahead (2 connections); download 50 Mbit/s last 10 s, 50 last 60 s, '
          'file 97 -> download slower than the file: source or network',
    ]);
  });

  // LOG-88RB32 (KPN box): a 6.3 Mbit/s episode came in at 3.2-5.4 Mbit/s and
  // froze at 0:34 / 1:21 while another player played it. Owner: extend the
  // read-ahead to every file, only when the provider allows 2+ connections.
  group('read-ahead for any file that comes in slower than it plays', () {
    const episode = Duration(minutes: 50);
    const episodeSize = 2362500000; // 6.3 Mbit/s over 50 min

    Map<Object?, Object?> s(int nowMs, int bytes,
            {int bufferedMs = 2000, int stalls = 0}) =>
        {
          'nowMs': nowMs,
          'bytes': bytes,
          'fileSizeBytes': episodeSize,
          'bufferedMs': bufferedMs,
          'stalls': stalls,
          'lastStallMs': 28300,
          'lastStallPosMs': 34000,
          'lastStallAheadMs': 100,
        };

    test('a thin buffer with the download behind the file = behind', () {
      final t = VodStallTracker();
      // 3.3 Mbit/s = 2.06 MB per 5 s.
      const step = 2062500;
      for (var i = 0; i <= 2; i++) {
        t.add(1, s(i * 5000, i * step), duration: episode);
        expect(t.downloadBehind, isFalse, reason: 'too early ($i)');
      }
      // The 4th look (15 s in).
      t.add(1, s(15000, 3 * step), duration: episode);
      expect(t.fileMbps!, closeTo(6.3, 0.05));
      expect(t.downloadBehind, isTrue);
    });

    test('a freeze with the download slower than the file = behind', () {
      final t = VodStallTracker();
      const step = 2062500;
      t.add(1, s(0, 0, bufferedMs: 20000), duration: episode);
      t.add(1, s(5000, step, bufferedMs: 20000), duration: episode);
      expect(t.downloadBehind, isFalse);
      final lines = t.add(1, s(10000, 2 * step, bufferedMs: 20000, stalls: 1),
          duration: episode);
      expect(lines.last, contains('download slower than the file'));
      expect(t.downloadBehind, isTrue);
    });

    test('a download that keeps up = not behind', () {
      final t = VodStallTracker();
      const step = 6250000; // 10 Mbit/s
      for (var i = 0; i <= 8; i++) {
        t.add(1, s(i * 5000, i * step), duration: episode);
      }
      expect(t.downloadBehind, isFalse);
    });

    int? plan(double mbps,
            {bool behind = true,
            bool iptv = true,
            required bool on,
            int? allowed}) =>
        VodStallLog.readAheadPlan(
            fileMbps: mbps,
            behind: behind,
            iptv: iptv,
            on: on,
            allowed: allowed);

    test('IPTV on: what the subscription allows', () {
      // A small file: never ahead of the download falling behind.
      expect(plan(6.3, on: true, behind: false, allowed: 3), isNull);
      // 1 connection or unknown: a second one would cut the first.
      expect(plan(6.3, on: true, allowed: 1), isNull);
      expect(plan(6.3, on: true), isNull);
      expect(plan(6.3, on: true, allowed: 2), 2);
      expect(plan(6.3, on: true, allowed: 5), 3);
      // Big files; unknown (an M3U) = 3, the viewer said it allows more.
      expect(plan(80, on: true), 3);
      expect(plan(80, on: true, allowed: 3), 3);
      expect(plan(80, on: true, allowed: 1), 1);
      expect(plan(80, on: true, allowed: 2), 2);
    });

    test('IPTV off: never a second connection, whatever the limit', () {
      for (final allowed in [null, 1, 2, 3, 10]) {
        expect(plan(80, on: false, allowed: allowed), 1, reason: '$allowed');
        expect(plan(6.3, on: false, allowed: allowed), isNull,
            reason: '$allowed');
      }
    });

    test('Media Hub on: as before; off: nothing', () {
      expect(plan(80, iptv: false, on: true, allowed: 3), 3);
      expect(plan(6.3, iptv: false, on: true, allowed: 3), 3);
      expect(
          plan(6.3, iptv: false, on: true, behind: false, allowed: 3), isNull);
      expect(plan(80, iptv: false, on: false, allowed: 3), isNull);
      expect(plan(6.3, iptv: false, on: false, allowed: 3), isNull);
    });
  });

  group('Faster downloads: a switch for Media Hub, one for IPTV', () {
    Channel movie(String playlistId, String url) => Channel(
        id: '$playlistId::xt_vod_1',
        rawId: 'xt_vod_1',
        playlistId: playlistId,
        name: 'Movie',
        group: 'Movies',
        url: url);
    PlaylistProfile playlist(String id, {int? max, bool unlimited = false}) =>
        PlaylistProfile(
            id: id,
            name: id,
            mode: 'xtream',
            sortOrder: 0,
            createdAt: DateTime(2026),
            maxConnections: max,
            unlimitedConnections: unlimited);

    test('which source a file comes from', () {
      final profiles = [
        playlist('one', max: 1),
        playlist('free', unlimited: true),
        playlist('m3u'),
      ];
      ReadAheadSource of(Channel c) =>
          PlaybackService.readAheadSourceOf(c, profiles);
      expect(of(movie('one', 'http://p/1.mkv')), (iptv: true, allowed: 1));
      expect(of(movie('free', 'http://p/1.mkv')), (iptv: true, allowed: 3));
      expect(of(movie('m3u', 'http://p/1.mkv')), (iptv: true, allowed: null));
      const hub = ArchiveService.playlistId;
      expect(of(movie(hub, 'https://d/1.mkv')), (iptv: false, allowed: 3));
      // An IPTV copy in a Media Hub title's Sources: the provider's file.
      HubIptvSources.debugCopy('http://p/copy.mkv', 'one');
      expect(of(movie(hub, 'http://p/copy.mkv')), (iptv: true, allowed: 1));
    });

    test('Media Hub on, IPTV off unless turned on; an old off stays off',
        () async {
      SharedPreferences.setMockInitialValues({});
      var storage = StorageService();
      await storage.init();
      expect(storage.getReadAhead(), isTrue);
      expect(storage.getReadAheadIptv(), isFalse);
      SharedPreferences.setMockInitialValues(
          {AppConstants.keyReadAhead: false});
      storage = StorageService();
      await storage.init();
      expect(storage.getReadAhead(), isFalse);
      expect(storage.getReadAheadIptv(), isFalse);
      // This device's own: never in a transfer, kept by a backup.
      await storage.setReadAheadIptv(true);
      expect(storage.exportForTransfer().toString(),
          isNot(contains(AppConstants.keyReadAheadIptv)));
    });

    testWidgets('the two rows', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = StorageService();
      await storage.init();
      final prefs = AppPreferences(storage);
      await prefs.init();
      late List<SettingsToggle> rows;
      await tester.pumpWidget(MultiProvider(
          providers: [
            Provider.value(value: storage),
            ChangeNotifierProvider.value(value: prefs),
          ],
          child: MaterialApp(home: Builder(builder: (context) {
            rows = SettingsCatalog(context, refresh: () {}).fasterDownloads();
            return const SizedBox();
          }))));
      expect([
        for (final r in rows) (r.title, r.value)
      ], [
        ('Faster downloads: Media Hub', true),
        ('Faster downloads: IPTV', false),
      ]);
      addTearDown(() {
        VodBuffering.readAhead = true;
        VodBuffering.readAheadIptv = false;
      });
      // It asks first (faster_downloads_test.dart).
      rows[1].onChanged(true);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Turn on'));
      await tester.pumpAndSettle();
      expect(storage.getReadAheadIptv(), isTrue);
      expect(VodBuffering.readAheadIptv, isTrue);
      expect(storage.getReadAhead(), isTrue);
      rows[0].onChanged(false);
      await tester.pump();
      expect(VodBuffering.readAhead, isFalse);
      expect(VodBuffering.readAheadIptv, isTrue);
      prefs.dispose();
    });
  });

  // 2026-12-13, Shield Pro freezes on big remuxes: one Send log must say the
  // ring's size, why, how long it plays, the player's own part and the heap.
  test('the read-ahead line says the ring, why, and how long it plays', () {
    final line = VodStallLog.readAheadOnLine({
      'on': true,
      'windowMb': 648,
      'nativeMemory': true,
      'sizeWhy': 'the memory free',
      'memFreeMb': 1300,
      'memTotalMb': 3020,
      'memKeepMb': 648,
      'playerBufferMb': 256,
      'heapUsedMb': 190,
      'heapMaxMb': 512,
    }, fileMbps: 111, connections: 1, big: true);
    expect(
        line,
        'VodBuffer: read-ahead on, up to 1 connection, 648 MB in memory '
        'outside the Java heap = 0:49 of this file at 111 Mbit/s (size: the '
        'memory free; box 1300 MB free of 3020, 648 kept for the rest); the '
        "player's own 256 MB = 0:19; Java heap 190 of 512 MB");
    // Kept at one by the switch: it says so.
    expect(
        VodStallLog.readAheadOnLine({'on': true, 'windowMb': 64},
            fileMbps: 80,
            connections: 1,
            big: true,
            off: 'Faster downloads: IPTV is off'),
        startsWith('VodBuffer: read-ahead on, up to 1 connection (Faster '
            'downloads: IPTV is off), 64 MB'));
    // An older box: today's ring, in the Java heap.
    expect(
        VodStallLog.readAheadOnLine(
            {'on': true, 'windowMb': 64, 'heapUsedMb': 300, 'heapMaxMb': 512},
            fileMbps: 80, connections: 3, big: false),
        'VodBuffer: read-ahead on (download slower than the file), up to 3 '
        'connections, 64 MB in memory in the Java heap = 0:07 of this file at '
        '80 Mbit/s; Java heap 300 of 512 MB');
  });
}
