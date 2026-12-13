import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/playlist_profile.dart';
import 'package:nox_iptv/screens/player_screen.dart';
import 'package:nox_iptv/screens/settings/add_playlist_screen.dart';
import 'package:nox_iptv/screens/settings/playlist_manager_screen.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/playback_service.dart';
import 'package:nox_iptv/services/playlist_file_import.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/constants.dart';
import 'package:nox_iptv/widgets/live_resume_hint.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Add Playlist > File (2026-12-05) with a stand-in for the system picker,
/// and Playlist Manager's line for such a playlist.

class _Manager extends PlaylistManager {
  _Manager(StorageService storage) : super(storage, CatalogDatabase());
  final entries = <PlaylistProfile>[];
  final added = <PlaylistProfile>[];
  final updated = <PlaylistProfile>[];
  final loads = <String>[];
  @override
  List<PlaylistProfile> get profiles => entries;
  @override
  Map<String, int>? summaryFor(String id) => null;
  @override
  DateTime? lastLoadedFor(String id) => null;
  @override
  bool isPlaylistEnabled(String id) => true;
  @override
  String? get error => null;
  @override
  bool get isLoading => false;
  @override
  Future<void> addPlaylist(PlaylistProfile profile) async {
    entries.add(profile);
    added.add(profile);
  }

  @override
  Future<void> updatePlaylist(PlaylistProfile profile) async {
    final i = entries.indexWhere((p) => p.id == profile.id);
    if (i >= 0) entries[i] = profile;
    updated.add(profile);
  }

  @override
  Future<void> switchPlaylistType(PlaylistProfile profile) =>
      updatePlaylist(profile);

  @override
  Future<void> loadPlaylist(String id) async => loads.add(id);
}

/// The system picker: hands back a file already copied (no real I/O in the
/// widget test's fake time).
class _Files extends PlaylistFileImport {
  _Files(Directory temp, this.next) : super(destination: temp);
  PickedPlaylistFile next;
  int picks = 0;
  @override
  bool get canPick => true;
  @override
  Future<PickedPlaylistFile?> pick() async {
    picks++;
    return next;
  }

  @override
  Future<void> pruneUnused(List<PlaylistProfile> profiles) async {}
}

void main() {
  late Directory temp;
  late File picked, oldCopy;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('vesper_add_file_');
    final dir = await Directory('${temp.path}/imported_playlists')
        .create(recursive: true);
    picked = await File('${dir.path}/1733500000000000-My List.m3u')
        .writeAsString('#EXTM3U\n#EXTINF:-1,One\nhttps://x/1\n');
    oldCopy = await File('${dir.path}/1733400000000000-Old.m3u')
        .writeAsString('#EXTM3U\n#EXTINF:-1,Old\nhttps://x/0\n');
  });
  tearDown(() async {
    await temp.delete(recursive: true);
  });

  /// Lets real file work (exists, delete) finish between frames.
  Future<void> settleIo(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Future<(_Manager, GlobalKey<NavigatorState>, List<Object>)> open(
      WidgetTester tester, _Files files,
      {String? edit,
      List<PlaylistProfile> entries = const [],
      double density = 1,
      bool tv = false,
      Channel? playingBehind}) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = density;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final storage = StorageService();
    await storage.init();
    final prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = tv;
    final manager = _Manager(storage)..entries.addAll(entries);
    final playback = PlaybackService(storage, manager);
    // The channel "Hold > to resume" offers.
    if (playingBehind != null) playback.setPendingResumeChannel(playingBehind);
    final epg = EpgService(storage);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MultiProvider(
        providers: [
          Provider.value(value: storage),
          ChangeNotifierProvider.value(value: prefs),
          ChangeNotifierProvider<PlaylistManager>.value(value: manager),
          ChangeNotifierProvider.value(value: playback),
          ChangeNotifierProvider<EpgService>.value(value: epg),
        ],
        child: MaterialApp(
            navigatorKey: navigator,
            builder: (context, child) => Stack(children: [
                  child!,
                  LiveResumeHint(navigatorKey: navigator),
                ]),
            home: const Scaffold(body: Text('home')))));
    navigator.currentState!.push(MaterialPageRoute(
        builder: (_) =>
            AddPlaylistScreen(editPlaylistId: edit, fileImport: files)));
    await tester.pumpAndSettle();
    return (manager, navigator, <Object>[playback, prefs, epg]);
  }

  Future<void> close(WidgetTester tester, List<Object> services) async {
    await tester.pumpWidget(const SizedBox());
    for (final s in services) {
      (s as ChangeNotifier).dispose();
    }
  }

  testWidgets('File: the picked copy is added as a playlist on this device',
      (tester) async {
    final files = _Files(
        temp, PickedPlaylistFile(file: picked, name: 'My List.m3u', size: 120));
    final (manager, _, services) = await open(tester, files);

    await tester.tap(find.text('File'));
    await tester.pumpAndSettle();
    expect(find.text('No file chosen yet.'), findsOneWidget);
    // Nothing chosen yet: Add Playlist says so and adds nothing.
    await tester.tap(find.widgetWithText(FilledButton, 'Add Playlist'));
    await tester.pumpAndSettle();
    expect(find.text('Choose a playlist file first.'), findsOneWidget);
    expect(manager.added, isEmpty);

    await tester.tap(find.text('Choose a file'));
    await tester.pumpAndSettle();
    expect(files.picks, 1);
    expect(find.text('My List.m3u · 1 KB'), findsOneWidget);
    expect(find.text('Choose another file'), findsOneWidget);
    // The file's name fills in the playlist's.
    expect(
        find.descendant(
            of: find.byType(TextField), matching: find.text('My List')),
        findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Add Playlist'));
    await settleIo(tester);
    final profile = manager.added.single;
    expect(profile.name, 'My List');
    expect(profile.mode, 'm3u');
    expect(profile.localFile, isTrue);
    expect(profile.m3uUrl, picked.uri.toString());
    expect(manager.loads, [profile.id]);
    expect(find.text('home'), findsOneWidget);
    // The added playlist keeps its copy.
    expect(await tester.runAsync(picked.exists), isTrue);
    await close(tester, services);
  });

  testWidgets('File: leaving without adding deletes the copy', (tester) async {
    final files = _Files(
        temp, PickedPlaylistFile(file: picked, name: 'My List.m3u', size: 120));
    final (_, navigator, services) = await open(tester, files);
    await tester.tap(find.text('File'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose a file'));
    await tester.pumpAndSettle();
    navigator.currentState!.pop();
    await tester.pumpAndSettle(); // the page goes: its dispose deletes
    await settleIo(tester);
    expect(await tester.runAsync(picked.exists), isFalse);
    await close(tester, services);
  });

  testWidgets('editing a file playlist: choose it again replaces the copy',
      (tester) async {
    final existing = PlaylistProfile(
        id: 'f1',
        name: 'Old list',
        mode: 'm3u',
        m3uUrl: oldCopy.uri.toString(),
        sortOrder: 0,
        createdAt: DateTime(2026),
        localFile: true);
    final files = _Files(
        temp, PickedPlaylistFile(file: picked, name: 'My List.m3u', size: 120));
    final (manager, _, services) =
        await open(tester, files, edit: 'f1', entries: [existing]);
    // Opens on File, never with the copy's path in the M3U URL field.
    expect(find.text('Current file: Old.m3u'), findsOneWidget);
    expect(find.text(oldCopy.uri.toString()), findsNothing);

    await tester.tap(find.text('Choose another file'));
    await tester.pumpAndSettle();
    // The name typed for this playlist stays.
    expect(
        find.descendant(
            of: find.byType(TextField), matching: find.text('Old list')),
        findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Save Changes'));
    await settleIo(tester);
    final saved = manager.updated.single;
    expect(saved.id, 'f1');
    expect(saved.name, 'Old list');
    expect(saved.localFile, isTrue);
    expect(saved.m3uUrl, picked.uri.toString());
    expect(await tester.runAsync(oldCopy.exists), isFalse);
    expect(await tester.runAsync(picked.exists), isTrue);
    await close(tester, services);
  });

  testWidgets('Playlist Manager shows the file, not its private path',
      (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final storage = StorageService();
    await storage.init();
    final manager = _Manager(storage)
      ..entries.add(PlaylistProfile(
          id: 'f1',
          name: 'Sports',
          mode: 'm3u',
          m3uUrl: picked.uri.toString(),
          sortOrder: 0,
          createdAt: DateTime(2026),
          localFile: true));
    final prefs = AppPreferences(storage)
      ..layoutMode = 'auto'
      ..palette = AppConstants.cyberpunkPalettes.first;
    await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider<PlaylistManager>.value(value: manager),
          ChangeNotifierProvider<AppPreferences>.value(value: prefs),
        ],
        child: MaterialApp(
            theme: ThemeData.dark(), home: const PlaylistManagerScreen())));
    await tester.pumpAndSettle();
    // The login rows are on the Login tab.
    await tester.tap(find.byKey(const ValueKey('playlist-tab-login')));
    await tester.pumpAndSettle();
    expect(find.text('File'), findsOneWidget);
    expect(find.text('My List.m3u'), findsOneWidget);
    expect(find.text(picked.uri.toString()), findsNothing);
    expect(find.text('M3U URL'), findsNothing);
    expect(find.text('Choose the file again'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    prefs.dispose();
  });

  group('on a TV box, a live channel playing behind', () {
    final live = Channel(
        id: 'p::tva',
        rawId: 'tva',
        playlistId: 'p',
        name: 'TVA',
        group: 'Quebec',
        url: 'http://host/live/1.ts');

    FocusNode rowOf(WidgetTester tester) =>
        Focus.of(tester.element(find.text('File')));
    // The phone's code panel keeps a spinner going.
    Future<void> frames(WidgetTester tester) async {
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
    }

    bool inField() =>
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<EditableText>() !=
        null;

    testWidgets('Right on File, then Down at once: the form, never live TV',
        (tester) async {
      final files = _Files(temp,
          PickedPlaylistFile(file: picked, name: 'My List.m3u', size: 120));
      final (_, _, services) =
          await open(tester, files, density: 2, tv: true, playingBehind: live);
      await tester.tap(find.text('File'));
      await frames(tester);
      rowOf(tester).requestFocus();
      await frames(tester);
      // A short press: it lands on the Name field, so the release comes with
      // a text field focused.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 100));
      expect(inField(), isTrue);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump(const Duration(milliseconds: 100));
      expect(inField(), isFalse, reason: 'on Choose a file');
      await tester.pump(const Duration(seconds: 2));
      await frames(tester);
      expect(find.byType(PlayerScreen), findsNothing);
      await close(tester, services);
    });

    testWidgets('Right held still brings the channel back', (tester) async {
      final files = _Files(temp,
          PickedPlaylistFile(file: picked, name: 'My List.m3u', size: 120));
      final (_, navigator, services) =
          await open(tester, files, density: 2, tv: true, playingBehind: live);
      // From the page under the form: nothing with a text field.
      navigator.currentState!.pop();
      await frames(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
      }
      expect(navigator.currentState!.canPop(), isFalse, reason: 'not yet');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.idle();
      expect(navigator.currentState!.canPop(), isTrue);
      // The player itself isn't under test: gone before it's drawn.
      navigator.currentState!.pop();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
      await close(tester, services);
    });

    testWidgets('Right on File again after its last field', (tester) async {
      final files = _Files(temp,
          PickedPlaylistFile(file: picked, name: 'My List.m3u', size: 120));
      final (_, _, services) = await open(tester, files, density: 2, tv: true);
      await tester.tap(find.text('File'));
      await frames(tester);
      // The form scrolled down: the Name field isn't built any more.
      tester
          .state<ScrollableState>(find
              .ancestor(
                  of: find.text('Playlist file'),
                  matching: find.byType(Scrollable))
              .first)
          .position
          .jumpTo(5000);
      await frames(tester);
      expect(find.text('Playlist name'), findsNothing);
      rowOf(tester).requestFocus();
      await frames(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await frames(tester);
      expect(inField(), isTrue);
      expect(rowOf(tester).hasFocus, isFalse);
      await close(tester, services);
    });
  });
}
