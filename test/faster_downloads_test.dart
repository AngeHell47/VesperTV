// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/playlist_profile.dart';
import 'package:nox_iptv/screens/settings/settings_catalog.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/faster_downloads.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/services/vod_buffering.dart';
import 'package:nox_iptv/utils/constants.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Turning on Faster downloads: IPTV (owner, 2026-12-13: "Vesper could deny
/// turning it on if it sees 1 connection. If it see mores give the warning
/// that it can take up to three connections during a heavy loaded movie").

PlaylistProfile _playlist(String name, {int? max, bool unlimited = false}) =>
    PlaylistProfile(
        id: name,
        name: name,
        mode: 'xtream',
        sortOrder: 0,
        createdAt: DateTime(2026),
        maxConnections: max,
        unlimitedConnections: unlimited);

class _Manager extends PlaylistManager {
  _Manager(StorageService storage, this.shown)
      : super(storage, CatalogDatabase());
  List<PlaylistProfile> shown;
  @override
  List<PlaylistProfile> get shownProfiles => shown;
}

final _one = _playlist('Home', max: 1);
final _two = _playlist('Work', max: 2);
final _ten = _playlist('Big', max: 10);
final _free = _playlist('Free', unlimited: true);
final _m3u = _playlist('List');

void main() {
  test('what the playlists allow', () {
    FasterDownloadsCheck of(List<PlaylistProfile> p) => FasterDownloadsCheck(p);
    expect(of([_one]).answer, FasterDownloadsAnswer.refuse);
    expect(of([_one, _one]).answer, FasterDownloadsAnswer.refuse);
    expect(of([_two]).answer, FasterDownloadsAnswer.warn);
    expect(of([_two]).most, 2);
    expect(of([_ten]).most, 3);
    expect(of([_free]).answer, FasterDownloadsAnswer.warn);
    expect(of([_free]).most, 3);
    expect(of([_m3u]).answer, FasterDownloadsAnswer.unknown);
    expect(of([]).answer, FasterDownloadsAnswer.unknown);
    // One that says 2, one that doesn't say: that one can take 3.
    expect(of([_two, _m3u]).answer, FasterDownloadsAnswer.warn);
    expect(of([_two, _m3u]).most, 3);
    // Mixed with one that allows 1: named.
    expect(of([_one, _two]).answer, FasterDownloadsAnswer.warn);
    expect(of([_one, _two]).most, 2);
    expect(of([_one, _two]).oneOnly, ['Home']);
    expect(of([_one, _m3u]).answer, FasterDownloadsAnswer.unknown);
    expect(of([_one, _m3u]).oneOnly, ['Home']);
  });

  group('the switch', () {
    late StorageService storage;
    late SettingsToggle row;

    Future<_Manager> open(WidgetTester tester, List<PlaylistProfile> shown,
        {bool on = false}) async {
      SharedPreferences.setMockInitialValues(
          {if (on) AppConstants.keyReadAheadIptv: true});
      storage = StorageService();
      await storage.init();
      final prefs = AppPreferences(storage);
      await prefs.init();
      VodBuffering.readAheadIptv = on;
      addTearDown(() => VodBuffering.readAheadIptv = false);
      final manager = _Manager(storage, shown);
      await tester.pumpWidget(MultiProvider(
          providers: [
            Provider.value(value: storage),
            ChangeNotifierProvider.value(value: prefs),
            ChangeNotifierProvider<PlaylistManager>.value(value: manager),
          ],
          child: MaterialApp(
              home: Scaffold(body: StatefulBuilder(builder: (context, refresh) {
            row = SettingsCatalog(context, refresh: () => refresh(() {}))
                .fasterDownloads()
                .singleWhere((r) => r.id == 'read_ahead_iptv');
            return Column(children: [
              Switch(
                  autofocus: true, value: row.value, onChanged: row.onChanged),
              Text(row.subtitle ?? ''),
            ]);
          })))));
      await tester.pumpAndSettle();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        prefs.dispose();
        manager.dispose();
      });
      return manager;
    }

    Future<void> press(WidgetTester tester) async {
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
    }

    void focusedOn(WidgetTester tester, String label) => expect(
        Focus.of(tester.element(find.text(label))).hasPrimaryFocus, isTrue,
        reason: label);

    void expectOn(bool on) {
      expect(storage.getReadAheadIptv(), on);
      expect(VodBuffering.readAheadIptv, on);
      expect(row.value, on);
    }

    testWidgets('1 connection: refused, stays off', (tester) async {
      await open(tester, [_one]);
      await press(tester);
      expect(
          find.text('Your provider allows 1 connection. A second one would '
              'cut the movie, so this stays off.'),
          findsOneWidget);
      expect(find.text('Turn on'), findsNothing);
      focusedOn(tester, 'OK');
      await press(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expectOn(false);
    });

    for (final (playlist, n) in [(_two, 2), (_ten, 3), (_free, 3)]) {
      testWidgets('${playlist.name}: warns with $n, Cancel focused',
          (tester) async {
        await open(tester, [playlist]);
        await press(tester);
        expect(
            find.text("A heavy movie can take up to $n of your provider's "
                'connections at once. If someone else uses the same account, '
                'a stream can be cut.'),
            findsOneWidget);
        // OK twice never turns it on.
        focusedOn(tester, 'Cancel');
        await press(tester);
        expectOn(false);

        await press(tester);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pumpAndSettle();
        focusedOn(tester, 'Turn on');
        await press(tester);
        expectOn(true);
        // Off never asks.
        await press(tester);
        expect(find.byType(AlertDialog), findsNothing);
        expectOn(false);
      });
    }

    testWidgets('an M3U: asks, Cancel focused, Back = off', (tester) async {
      await open(tester, [_m3u]);
      await press(tester);
      expect(
          find.text("VesperTV can't see how many connections your provider "
              'allows. Only turn it on if it allows more than one.'),
          findsOneWidget);
      focusedOn(tester, 'Cancel');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expectOn(false);
      await press(tester);
      await tester.tap(find.text('Turn on'));
      await tester.pumpAndSettle();
      expectOn(true);
    });

    testWidgets('mixed: names the playlists that stay on 1', (tester) async {
      await open(tester, [_one, _ten, _playlist('Cabin', max: 1)]);
      await press(tester);
      expect(find.textContaining('up to 3 of'), findsOneWidget);
      expect(find.textContaining('Stays on 1 connection: Home, Cabin.'),
          findsOneWidget);
      focusedOn(tester, 'Cancel');
      await tester.tap(find.text('Turn on'));
      await tester.pumpAndSettle();
      expectOn(true);
      expect(row.subtitle, 'Off for Home, Cabin: 1 connection');
    });

    testWidgets('only the playlists this viewer sees count', (tester) async {
      final manager = await open(tester, [_one]);
      manager.shown = [_two];
      await press(tester);
      expect(find.textContaining('up to 2 of'), findsOneWidget);
      await press(tester);
    });

    testWidgets('on, and the account allows 1 now: the row says so',
        (tester) async {
      await open(tester, [_one, _two], on: true);
      expect(find.text('Off for Home: 1 connection'), findsOneWidget);
      // Nothing while it's off.
      await press(tester);
      expectOn(false);
      expect(row.subtitle, isNull);
    });
  });
}
