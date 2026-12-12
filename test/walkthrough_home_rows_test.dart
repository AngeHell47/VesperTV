import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/archive_models.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/screens/home_screen.dart';
import 'package:nox_iptv/screens/walkthrough/steps/profile_steps.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/archive_cache.dart';
import 'package:nox_iptv/services/archive_service.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/home_rows.dart';
import 'package:nox_iptv/services/playback_service.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/services/vesper_ai/watch_list.dart';
import 'package:nox_iptv/services/viewer_profile_service.dart';
import 'package:nox_iptv/utils/constants.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'native_live_zap_test.dart' show ZapStorage;
import 'wide_guide_back_test.dart' show GuidePlaylist;

class _Cache extends ArchiveCache {
  @override
  Future<List<ArchiveMeta>> read(
          String sourceKey, ArchiveCatalog catalog) async =>
      const [];
  @override
  Future<DateTime?> fetchedAt(String sourceKey, ArchiveCatalog catalog) async =>
      null;
  @override
  Future<void> write(String sourceKey, ArchiveCatalog catalog,
      List<ArchiveMeta> items) async {}
}

const _source = ArchiveSource(
    manifestUrl: 'https://source.example/manifest.json',
    name: 'Source',
    catalogs: [
      ArchiveCatalog(type: ArchiveType.movie, id: 'all', name: 'All')
    ]);

/// A viewer's saved rows before the walkthrough: their own order, one row
/// already hidden.
const _before = ['watchlist', 'continue', '-new_movies'];

/// The walkthrough's Home rows page against the real Home: what it saves is
/// what Home's own "Edit Home rows" saves, and Home shows it.
void main() {
  late ZapStorage storage;
  late GuidePlaylist playlist;
  late PlaybackService playback;
  late AppPreferences prefs;
  late ViewerProfileService viewers;
  late EpgService epg;
  late ArchiveService archive;

  /// A Home with two rows that have something in them: Continue Watching
  /// (Heat) and the Watch list (Ronin).
  Future<void> setUpHome(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler(
            'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
            (_) async => const StandardMessageCodec().encodeMessage([null]));
    SharedPreferences.setMockInitialValues({
      AppConstants.keyArchiveSources: jsonEncode([_source.toJson()])
    });
    storage = ZapStorage();
    await storage.init();
    await storage.setHomeRows(_before);
    playlist = GuidePlaylist(storage);
    playback = PlaybackService(storage, playlist);
    prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = true;
    viewers = ViewerProfileService(storage, playlist, playback);
    epg = EpgService(storage);
    archive = ArchiveService(storage, cache: _Cache());

    Channel movie(int id, String name) => Channel(
        id: 'p::xt_vod_$id',
        rawId: 'xt_vod_$id',
        playlistId: 'p',
        name: name,
        group: 'Movies',
        url: 'https://example.com/movie/$id.mkv');
    final heat = movie(5, 'Heat');
    await playback.recordWatched(heat);
    await storage.setLastPosition(heat.id, 60000);
    await WatchList.instance
        .add(storage, WatchListItem(channel: movie(7, 'Ronin')));
  }

  Future<void> show(WidgetTester tester, Widget screen) async {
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
      of: find.byWidgetPredicate((w) => w.runtimeType.toString() == '_HomeCard',
          description: 'Home card'),
      matching: find.text(text));

  /// Every saved Home rows entry, whatever profile it belongs to.
  Future<Map<String, List<String>>> savedRows() async {
    final raw = await SharedPreferences.getInstance();
    return {
      for (final key in raw.getKeys())
        if (key.contains(AppConstants.keyHomeRows)) key: raw.getStringList(key)!
    };
  }

  testWidgets("the page saves exactly what Home's own editor saves",
      (tester) async {
    await setUpHome(tester);

    // Home's own editor: hold a card > Edit Home rows, switch two rows.
    await show(tester, const HomeScreen());
    await tester.longPress(card('Heat'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit Home rows…'));
    await tester.pumpAndSettle();
    Finder inDialog(String text) =>
        find.descendant(of: find.byType(Dialog), matching: find.text(text));
    for (final row in ['Watch list', 'New movies']) {
      await tester.ensureVisible(inDialog(row));
      await tester.tap(inDialog(row));
      await tester.pumpAndSettle();
    }
    await tester.ensureVisible(inDialog('Done'));
    await tester.tap(inDialog('Done'));
    await tester.pumpAndSettle();
    final byHome = await savedRows();
    // Recent recordings: off by default (2026-12-12).
    expect(HomeRows.load(storage).hidden,
        {HomeRowKind.watchList, HomeRowKind.recordings});

    // The same two rows on the walkthrough's page, from the same start.
    await tester.pumpWidget(const SizedBox.shrink());
    await storage.setHomeRows(_before);
    await show(tester, const HomeRowsPage());
    for (final row in ['Watch list', 'New movies']) {
      await tester.ensureVisible(find.text(row));
      await tester.tap(find.text(row));
      await tester.pumpAndSettle();
    }
    expect(await savedRows(), byHome);
    // The viewer's order is kept, not reset to the default one.
    expect(HomeRows.load(storage).order.take(2),
        [HomeRowKind.watchList, HomeRowKind.continueWatching]);

    // A Home opened afterwards shows them.
    await tester.pumpWidget(const SizedBox.shrink());
    await show(tester, const HomeScreen());
    expect(card('Heat'), findsOneWidget);
    expect(card('Ronin'), findsNothing);
    expect(find.text('Watch list'), findsNothing);

    await close(tester);
  });

  testWidgets('a Home open underneath takes the change and keeps it',
      (tester) async {
    await setUpHome(tester);
    await show(tester, const HomeScreen());
    expect(card('Ronin'), findsOneWidget);

    final navigator =
        tester.state<NavigatorState>(find.byType(Navigator).first);
    navigator
        .push(MaterialPageRoute<void>(builder: (_) => const HomeRowsPage()));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Watch list'));
    await tester.tap(find.text('Watch list'));
    await tester.pumpAndSettle();
    navigator.pop();
    await tester.pumpAndSettle();

    expect(card('Ronin'), findsNothing);
    expect(card('Heat'), findsOneWidget);

    // Home saving its rows later (hold > Hide this row) must not bring the
    // hidden row back from an old list.
    await tester.longPress(card('Heat'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hide this row'));
    await tester.pumpAndSettle();
    expect(HomeRows.load(storage).hidden, contains(HomeRowKind.watchList));
    expect(
        HomeRows.load(storage).hidden, contains(HomeRowKind.continueWatching));

    await close(tester);
  });
}
