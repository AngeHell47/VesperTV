import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/epg_program.dart';
import 'package:nox_iptv/models/playlist_profile.dart';
import 'package:nox_iptv/models/viewer_profile.dart';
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
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Hide Group only greyed the row and saved 30 s later: closed, updated or
/// on another profile before that, the group was back (2026-12-13). It is
/// saved at once now; the greyed row keeps its place, with Cancel Hide.
class _DirStorage extends StorageService {
  _DirStorage(this.dir);
  final Directory dir;
  @override
  Future<String> rawCachePath(String name, String ext) async =>
      '${dir.path}/$name.$ext';
  @override
  Future<String?> cacheFilePath(String name) async {
    final f = File('${dir.path}/$name.json');
    return f.existsSync() ? f.path : null;
  }

  @override
  Future<String?> readCacheFile(String name) async {
    final f = File('${dir.path}/$name.json');
    return f.existsSync() ? f.readAsStringSync() : null;
  }

  @override
  Future<void> writeCacheFile(String name, String content) async =>
      File('${dir.path}/$name.json').writeAsStringSync(content);

  @override
  Future<void> deleteCacheFile(String name) async {
    final f = File('${dir.path}/$name.json');
    if (f.existsSync()) f.deleteSync();
  }
}

class _NoGuide extends EpgService {
  _NoGuide(super.storage);
  @override
  List<EpgProgram> getPrograms(String channelId) => [];
}

void main() {
  late PlaylistManager manager;
  late StorageService storage;

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler(
            'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
            (_) async => const StandardMessageCodec().encodeMessage([null]));
  });

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> pumpHome(WidgetTester tester, {bool kids = false}) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({AppConstants.keyShowClock: false});
    late AppPreferences prefs;
    late CatalogDatabase catalog;
    late Directory temp;
    await tester.runAsync(() async {
      temp = await Directory.systemTemp.createTemp('vesper_hide_now_');
      storage = _DirStorage(temp);
      await storage.init();
      if (kids) {
        await storage.setViewerProfiles([
          ViewerProfile.main(),
          ViewerProfile(
              id: 'kid',
              name: 'Kid',
              colorIndex: 1,
              isRestricted: true,
              createdAt: DateTime(2026)),
        ]);
        await storage.setActiveViewerId('kid');
        await storage
            .setShownGroups('home', {'News', 'Sports', 'Music', 'Action'});
      }
      prefs = AppPreferences(storage);
      await prefs.init();
      prefs.isTelevision = true;
      prefs.guideViewMode = 'live';
      prefs.keepGroupsOpen = true;
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      catalog = CatalogDatabase(databasePath: '${temp.path}/catalog.db');
      manager = PlaylistManager(storage, catalog);
      final file = File('${temp.path}/home.m3u');
      String live(String group, String name, int n) =>
          '#EXTINF:-1 tvg-id="$name" group-title="$group",$name\n'
          'http://x/live/u/p/$n.ts';
      String movie(String group, String name, int n) =>
          '#EXTINF:-1 group-title="$group",$name\nhttp://x/movie/u/p/$n.mkv';
      await file.writeAsString([
        '#EXTM3U',
        live('News', 'CNN', 1),
        live('Sports', 'TSN', 2),
        live('Music', 'MTV', 3),
        movie('Action', 'Heat (1995)', 10),
        movie('Bollywood', 'Lagaan (2001)', 11),
        movie('Drama', 'Dune (2021)', 12),
        '#EXTINF:-1 group-title="Bollywood",Taarak Mehta S01 E01',
        'http://x/series/u/p/20.mkv',
        '',
      ].join('\n'));
      await manager.addPlaylist(PlaylistProfile(
          id: 'home',
          name: 'home',
          mode: 'm3u',
          m3uUrl: Uri.file(file.path).toString(),
          enabled: true,
          sortOrder: 0,
          createdAt: DateTime(2026)));
      await manager.loadPlaylist('home');
      // The kids profile in use is read here.
      manager.applyActiveViewer();
      expect(manager.activeViewerRestricted, kids);
      await manager.ensureCategoriesLoaded(
          'home', const ['Action', 'Bollywood', 'Drama'], 'vod');
      await manager
          .ensureCategoriesLoaded('home', const ['Bollywood'], 'series');
    });
    final playback = PlaybackService(storage, manager);
    final epg = _NoGuide(storage);
    final viewers = ViewerProfileService(storage, manager, playback);
    await tester.pumpWidget(MultiProvider(
        providers: [
          Provider.value(value: storage),
          ChangeNotifierProvider.value(value: prefs),
          ChangeNotifierProvider<PlaylistManager>.value(value: manager),
          ChangeNotifierProvider.value(value: playback),
          ChangeNotifierProvider<EpgService>.value(value: epg),
          ChangeNotifierProvider.value(value: viewers),
          ChangeNotifierProvider(create: (_) => ArchiveService(storage)),
        ],
        child: MaterialApp(
            navigatorObservers: [appRouteObserver],
            home: const TvHomeScreen())));
    await settle(tester);
    await tester.pump(const Duration(seconds: 4));
    await settle(tester);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
      // A category load notifies a moment later: before the dispose.
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2500)));
      playback.dispose();
      viewers.dispose();
      manager.dispose();
      prefs.dispose();
      epg.dispose();
      await tester.runAsync(() async {
        await catalog.close();
        try {
          await temp.delete(recursive: true);
        } catch (_) {}
      });
      await tester.pump(const Duration(minutes: 1));
    });
  }

  Finder row(String title) => find.byKey(ValueKey('home::$title'));

  bool greyed(WidgetTester tester, String title) => tester
      .widgetList<Opacity>(
          find.descendant(of: row(title), matching: find.byType(Opacity)))
      .any((o) => o.opacity == 0.4);

  bool focused(WidgetTester tester, String title) {
    final at = FocusManager.instance.primaryFocus?.context;
    if (at == null) return false;
    final key = tester.element(row(title)).widget.key;
    var found = false;
    at.visitAncestorElements((e) {
      found = e.widget.key == key;
      return !found;
    });
    return found;
  }

  Future<void> holdOk(WidgetTester tester, String title) async {
    Focus.of(tester.element(
            find.descendant(of: row(title), matching: find.byType(Text)).first))
        .requestFocus();
    await settle(tester);
    expect(focused(tester, title), isTrue);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 700));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await settle(tester);
  }

  Future<void> choose(WidgetTester tester, String title, String what) async {
    await holdOk(tester, title);
    await tester.tap(find.text(what));
    await settle(tester);
  }

  /// Opens a main tab: the tabs column folds while the remote is past it.
  Future<void> tab(WidgetTester tester, String name) async {
    if (find.text(name).evaluate().isEmpty) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await settle(tester);
    }
    await tester.tap(find.text(name).first);
    await settle(tester);
  }

  /// What a fresh start would read.
  Future<bool> savedHidden(WidgetTester tester, String type, String title,
      {bool kids = false}) async {
    final fresh = StorageService();
    await tester.runAsync(fresh.init);
    if (kids) return !fresh.getShownGroups('home').contains(title);
    final session = manager.isGroupSavedHidden('home', type, title);
    final stored = fresh.getHiddenGroups('home');
    expect(stored.any((k) => k.contains(title)), session,
        reason: 'storage and memory agree: $stored');
    return session;
  }

  testWidgets('Hide Group is saved at once; the row stays, greyed, focused',
      (tester) async {
    await pumpHome(tester);
    final before = tester.getTopLeft(row('Sports')).dy;
    await choose(tester, 'Sports', 'Hide Group');

    expect(await savedHidden(tester, 'tv', 'Sports'), isTrue);
    expect(manager.visibleChannels(category: 'tv').map((c) => c.name),
        isNot(contains('TSN')));
    expect(greyed(tester, 'Sports'), isTrue);
    expect(greyed(tester, 'News'), isFalse);
    expect(tester.getTopLeft(row('Sports')).dy, before, reason: 'in its place');
    expect(focused(tester, 'Sports'), isTrue);

    // The remote walks on and back.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(tester);
    expect(focused(tester, 'Music'), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(tester);
    expect(focused(tester, 'Sports'), isTrue);

    // 30 s later the row goes, the hide stays, the remote is somewhere.
    await tester.pump(const Duration(seconds: 31));
    await settle(tester);
    expect(row('Sports'), findsNothing);
    expect(await savedHidden(tester, 'tv', 'Sports'), isTrue);
    expect(FocusManager.instance.primaryFocus?.context?.mounted, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the home closed right after Hide Group: still hidden',
      (tester) async {
    await pumpHome(tester);
    await choose(tester, 'Sports', 'Hide Group');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 31));
    expect(await savedHidden(tester, 'tv', 'Sports'), isTrue);
  });

  testWidgets('Cancel Hide shows it again, saved at once', (tester) async {
    await pumpHome(tester);
    await choose(tester, 'Sports', 'Hide Group');
    await choose(tester, 'Sports', 'Cancel Hide');
    expect(await savedHidden(tester, 'tv', 'Sports'), isFalse);
    expect(greyed(tester, 'Sports'), isFalse);
    expect(focused(tester, 'Sports'), isTrue);
    expect(manager.visibleChannels(category: 'tv').map((c) => c.name),
        contains('TSN'));
    // The first hide's 30 s do nothing any more.
    await tester.pump(const Duration(seconds: 31));
    await settle(tester);
    expect(row('Sports'), findsOneWidget);
    expect(await savedHidden(tester, 'tv', 'Sports'), isFalse);
  });

  testWidgets('the open group hidden: Right and back never lose the remote',
      (tester) async {
    await pumpHome(tester);
    await tester.tap(row('Sports'));
    await settle(tester);
    await choose(tester, 'Sports', 'Hide Group');
    expect(focused(tester, 'Sports'), isTrue);
    for (final key in [
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.arrowLeft,
      LogicalKeyboardKey.arrowDown,
    ]) {
      await tester.sendKeyEvent(key);
      await settle(tester);
      final at = FocusManager.instance.primaryFocus;
      expect(at is FocusScopeNode, isFalse, reason: '$key: $at');
      expect(at?.context?.mounted, isTrue, reason: '$key');
    }
    await tester.pump(const Duration(seconds: 31));
    await settle(tester);
    expect(row('Sports'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('shown again elsewhere meanwhile: not greyed any more',
      (tester) async {
    await pumpHome(tester);
    await choose(tester, 'Sports', 'Hide Group');
    await manager.setGroupHidden('home', 'Sports', false);
    await settle(tester);
    expect(greyed(tester, 'Sports'), isFalse);
    await tester.pump(const Duration(seconds: 31));
    await settle(tester);
    expect(row('Sports'), findsOneWidget);
  });

  testWidgets('a Movies category: hidden on its tab, saved at once, cancelled',
      (tester) async {
    await pumpHome(tester);
    await tab(tester, 'Movies');
    expect(row('Bollywood'), findsOneWidget);
    await choose(tester, 'Bollywood', 'Hide Group');
    expect(manager.isGroupSavedHidden('home', 'vod', 'Bollywood'), isTrue);
    expect(manager.isGroupSavedHidden('home', 'series', 'Bollywood'), isFalse);
    expect(greyed(tester, 'Bollywood'), isTrue);
    expect(focused(tester, 'Bollywood'), isTrue);

    // The TV Shows category of that name isn't greyed.
    await tab(tester, 'TV Shows');
    expect(row('Bollywood'), findsOneWidget);
    expect(greyed(tester, 'Bollywood'), isFalse);
    await tab(tester, 'Movies');
    expect(greyed(tester, 'Bollywood'), isTrue);
    await choose(tester, 'Bollywood', 'Cancel Hide');
    expect(await savedHidden(tester, 'vod', 'Bollywood'), isFalse);
    expect(greyed(tester, 'Bollywood'), isFalse);
    expect(focused(tester, 'Bollywood'), isTrue);
  });

  testWidgets('a kids profile: off its allowed groups at once, and back',
      (tester) async {
    await pumpHome(tester, kids: true);
    expect(await savedHidden(tester, 'tv', 'Sports', kids: true), isFalse);
    await choose(tester, 'Sports', 'Hide Group');
    expect(await savedHidden(tester, 'tv', 'Sports', kids: true), isTrue);
    expect(greyed(tester, 'Sports'), isTrue);
    expect(focused(tester, 'Sports'), isTrue);
    await choose(tester, 'Sports', 'Cancel Hide');
    expect(await savedHidden(tester, 'tv', 'Sports', kids: true), isFalse);
    expect(greyed(tester, 'Sports'), isFalse);
  });
}
