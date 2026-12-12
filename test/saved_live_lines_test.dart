import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/playlist_profile.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/playlist_edits.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/saved_live_channels.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/constants.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// An M3U line without a tvg-id is known by its place in the file
/// (`ch_<n>`). MattTheTekie (Discord, 2026-12-06, LOG-5KKYAS: one M3U, 53k
/// live lines, Japanese channels with no guide id) sorted his Japanese group
/// A-Z; the provider's next file had lines added above, every `ch_<n>` now
/// named the channel one line up, and the saved order (and anything else
/// kept by those ids) landed on other channels: "it completely mixes up the
/// Japanese and English alphabet ... Some is alphabetized tho". What the
/// viewer saved now follows its channel.
class _DirStorage extends StorageService {
  _DirStorage(this.dir);
  final Directory dir;
  @override
  Future<String> rawCachePath(String name, String ext) async =>
      '${dir.path}/$name.$ext';
  @override
  Future<String?> cacheFilePath(String name) async {
    final f = File('${dir.path}/$name.json');
    return await f.exists() ? f.path : null;
  }

  @override
  Future<void> writeCacheFile(String name, String content) =>
      File('${dir.path}/$name.json').writeAsString(content);

  @override
  Future<void> deleteCacheFile(String name) async {
    final f = File('${dir.path}/$name.json');
    if (await f.exists()) await f.delete();
  }
}

/// His group, as the provider lists it: no tvg-id, Xtream-style links.
const _japan = [
  ('[JAPAN] テレビ朝日', 201),
  ('[JAPAN] TBS', 202),
  ('[JAPAN] テレ東', 203),
  ('[JAPAN] フジテレビ', 204),
  ('[JAPAN] 日テレNEWS24', 205),
  ('[JAPAN] TBS NEWS DIG', 206),
];

List<String> _rows({List<(String, int, String)> above = const []}) => [
      for (final (name, stream, group) in above) ...[
        '#EXTINF:-1 tvg-id="" group-title="$group",$name',
        'http://x/live/u/pw/$stream.ts',
      ],
      '#EXTINF:-1 tvg-id="tsn1" group-title="SPORTS",TSN 1',
      'http://x/live/u/pw/101.ts',
      for (final (name, stream) in _japan) ...[
        '#EXTINF:-1 tvg-id="" group-title="JAPAN",$name',
        'http://x/live/u/pw/$stream.ts',
      ],
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SavedLiveKey', () {
    Channel ch(String name, String url) => Channel(
        id: 'p::ch_1',
        rawId: 'ch_1',
        playlistId: 'p',
        name: name,
        group: 'JAPAN',
        url: url);

    test('a line id is ch_ and digits', () {
      expect(SavedLiveKey.isLineId('ch_12'), isTrue);
      expect(SavedLiveKey.isLineId('ch_'), isFalse);
      expect(SavedLiveKey.isLineId('ch_1a'), isFalse);
      expect(SavedLiveKey.isLineId('tsn1'), isFalse);
      expect(SavedLiveKey.isLineId('xt_live_5'), isFalse);
    });

    test('ids follow all at once', () {
      // Two lines trading places both land right.
      expect(
          SavedLiveChannels.followList(
              ['a', 'ch_3', 'ch_4', 'b'], {'ch_3': 'ch_4', 'ch_4': 'ch_3'}),
          ['a', 'ch_4', 'ch_3', 'b']);
      // Moved onto an id the list still has unmoved: that one keeps its place.
      expect(
          SavedLiveChannels.followList(['ch_1', 'x', 'ch_2'], {'ch_1': 'ch_2'}),
          ['x', 'ch_2']);
      final same = ['a'];
      expect(identical(SavedLiveChannels.followList(same, {'b': 'c'}), same),
          isTrue);
      expect(
          SavedLiveChannels.followKeys(
              {'ch_3': 'TBS', 'ch_4': 'テレ東', 'ch_9': 'kept'},
              {'ch_3': 'ch_4', 'ch_4': 'ch_9'}),
          {'ch_9': 'kept', 'ch_4': 'TBS'});
      expect(
          SavedLiveChannels.followSet(
              {'ch_3', 'ch_4'}, {'ch_3': 'ch_4', 'ch_4': 'ch_5'}),
          {'ch_4', 'ch_5'});
    });

    test('another channel on the line: another name, its stream not the same',
        () {
      const tbs = SavedLiveKey('202', '[JAPAN] TBS', 'JAPAN');
      final tbsAgain = ch('[JAPAN] TBS', 'http://x/u/pw/202.ts');
      final renamed = ch('TBS HD', 'http://x/u/pw/202.ts');
      final other = ch('[JAPAN] テレ東', 'http://x/u/pw/203.ts');
      final noStream = ch('[JAPAN] テレ東', 'http://x/tv/index.m3u8');
      expect(tbs.mayNotBe(tbsAgain), isFalse);
      expect(tbs.mayNotBe(renamed), isFalse, reason: 'same stream: renamed');
      expect(tbs.mayNotBe(other), isTrue);
      expect(tbs.clearlyNot(other), isTrue);
      expect(tbs.mayNotBe(noStream), isTrue);
      expect(tbs.clearlyNot(noStream), isFalse,
          reason: 'no stream to tell: maybe the same channel renamed');
    });
  });

  group('PlaylistManager', () {
    late PlaylistManager manager;
    late _DirStorage storage;
    late File list;
    late CatalogDatabase catalog;
    late Directory temp;

    Future<void> write(List<String> rows) =>
        list.writeAsString(['#EXTM3U', ...rows, ''].join('\n'));

    Future<void> settle() => Future<void>.delayed(Duration.zero);

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      temp = await Directory.systemTemp.createTemp('vesper_lines_');
      addTearDown(() => temp.delete(recursive: true));
      storage = _DirStorage(temp);
      await storage.init();
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      catalog = CatalogDatabase(databasePath: '${temp.path}/catalog.db');
      addTearDown(catalog.close);
      manager = PlaylistManager(storage, catalog);
      addTearDown(manager.dispose);
      list = File('${temp.path}/p.m3u');
      await write(_rows());
      await manager.addPlaylist(PlaylistProfile(
          id: 'p',
          name: 'Home',
          mode: 'm3u',
          m3uUrl: Uri.file(list.path).toString(),
          sortOrder: 0,
          createdAt: DateTime(2026)));
      await manager.loadPlaylist('p');
    });

    /// A channel by its stream number (the one thing that never moves).
    Channel stream(int n) => manager
        .editorSession('p')!
        .allLiveChannels
        .firstWhere((c) => c.url.endsWith('/$n.ts'));
    List<String> japan() => [
          for (final c in manager.visibleChannels(
              playlistId: 'p', groupTitle: 'JAPAN', category: 'tv'))
            c.name
        ];
    List<String> favourites() =>
        [for (final c in manager.orderedFavoriteLiveChannels()) c.name];
    Map<String, SavedLiveKey> keys() => SavedLiveChannels.decode(
        storage.getSavedLiveKeys(AppConstants.mainViewerId));

    Future<void> update(List<String> rows) async {
      await write(rows);
      await manager.loadPlaylist('p');
      await settle();
    }

    test('his A-Z order, favourite, hide, rename and backup follow the lines',
        () async {
      // The editor's A-Z (localeCompare puts Latin before kana before
      // kanji), saved as the TV lists the group.
      final az = [202, 206, 201, 203, 204, 205];
      await manager
          .setChannelOrder('p', 'JAPAN', [for (final n in az) stream(n).id]);
      expect(japan(), [
        '[JAPAN] TBS',
        '[JAPAN] TBS NEWS DIG',
        '[JAPAN] テレビ朝日',
        '[JAPAN] テレ東',
        '[JAPAN] フジテレビ',
        '[JAPAN] 日テレNEWS24',
      ]);
      await manager.toggleFavorite(stream(204));
      await manager.toggleChannelHidden(stream(206));
      final s = manager.editorSession('p')!;
      await s.saveEdits(PlaylistEdits(
        names: {stream(203).rawId: 'TV Tokyo'},
        fallbacks: {
          stream(202).rawId: [stream(206).id],
        },
      ));
      await settle();

      // The provider's next file: a channel without a tvg-id added on top,
      // so every ch_<n> below names the channel one line up.
      await update(_rows(above: [('CNN', 100, 'NEWS')]));
      expect(stream(203).rawId, isNot('ch_4'), reason: 'the ids did move');

      expect(
          japan(),
          [
            '[JAPAN] TBS',
            '[JAPAN] テレビ朝日',
            'TV Tokyo',
            '[JAPAN] フジテレビ',
            '[JAPAN] 日テレNEWS24',
          ],
          reason: 'still A-Z; TBS NEWS DIG still hidden; the rename on テレ東');
      expect(favourites(), ['[JAPAN] フジテレビ']);
      expect(s.isLiveHidden(stream(206).rawId), isTrue);
      expect(s.isLiveHidden(stream(205).rawId), isFalse);
      expect(stream(203).name, 'TV Tokyo');
      expect(stream(202).name, '[JAPAN] TBS');
      expect(s.edits.fallbacks, {
        stream(202).rawId: [stream(206).id],
      });
      expect(storage.getFavorites(), {stream(204).id});
    });

    test("an editor channel number follows its channel's line", () async {
      final s = manager.editorSession('p')!;
      await s.saveEdits(PlaylistEdits(numbers: {stream(205).rawId: 9}));
      await settle();
      final before = stream(205).rawId;
      expect(stream(205).number, 9);

      // A line added on top: every ch_<n> below names the channel one up.
      await update(_rows(above: [('CNN', 100, 'NEWS')]));
      expect(stream(205).rawId, isNot(before), reason: 'the ids did move');
      expect(stream(205).number, 9);
      expect(s.edits.numbers, {stream(205).rawId: 9});
      expect(stream(204).number, isNot(9),
          reason: 'not left on the channel that took the old line');
    });

    test('two saved lines that swap places both follow', () async {
      await manager.setChannelOrder('p', 'JAPAN', [
        for (final n in [202, 203, 201, 204, 205, 206]) stream(n).id
      ]);
      await manager.toggleFavorite(stream(202));
      final rows = _rows();
      // The provider puts テレ東 above TBS: ch_3 and ch_4 trade channels.
      final tbs = rows.indexOf('http://x/live/u/pw/202.ts') - 1;
      final swapped = [
        ...rows.sublist(0, tbs),
        ...rows.sublist(tbs + 2, tbs + 4),
        ...rows.sublist(tbs, tbs + 2),
        ...rows.sublist(tbs + 4),
      ];
      await update(swapped);
      expect(japan().take(2), ['[JAPAN] TBS', '[JAPAN] テレ東']);
      expect(favourites(), ['[JAPAN] TBS']);
      expect(storage.getFavorites(), {stream(202).id});
    });

    test("another device's list, synced in, never moves this one's", () async {
      await manager.toggleFavorite(stream(204));
      await update(_rows(above: [('CNN', 100, 'NEWS')]));
      expect(favourites(), ['[JAPAN] フジテレビ']);
      // A device still on the old file: フジテレビ was ch_5 there, which this
      // list gives テレ東. Its favourite and key arrive through sync.
      final old = SavedLiveKey.of(stream(204));
      await storage.setFavorites({'p::ch_5'});
      final keyed = SavedLiveChannels.encode({'p::ch_5': old});
      await storage.setSavedLiveKeys(keyed, AppConstants.mainViewerId);
      await storage.setSavedLineKeys(keyed, AppConstants.mainViewerId);
      manager.applyActiveViewer();
      await settle();
      expect(storage.getFavorites(), {'p::ch_5'},
          reason: 'the same list again: nothing moves');
      expect(keys()['p::ch_5'], old, reason: 'and its identity is kept');
      // This device's own next load finds フジテレビ where it is.
      await update(_rows(above: [('CNN', 100, 'NEWS')]));
      expect(favourites(), ['[JAPAN] フジテレビ']);
    });

    test('a sync on a list first checked with nothing saved moves nothing',
        () async {
      await update(_rows(above: [('CNN', 100, 'NEWS')]));
      // Nothing saved on this device yet; another device's favourite and its
      // identity arrive, made on the old file (フジテレビ was ch_5 there).
      final old = SavedLiveKey.of(stream(204));
      await storage.setFavorites({'p::ch_5'});
      await storage.setSavedLiveKeys(SavedLiveChannels.encode({'p::ch_5': old}),
          AppConstants.mainViewerId);
      manager.applyActiveViewer();
      await settle();
      expect(storage.getFavorites(), {'p::ch_5'});
      expect(keys()['p::ch_5'], old);
    });

    test("an older build's rewrite of the shared key never moves a favourite",
        () async {
      await manager.toggleFavorite(stream(204));
      // 1.0.74 on another device, on its own file, rewrote the key it shares
      // with this build to the channel on its line (日テレNEWS24).
      await storage.setSavedLiveKeys(
          SavedLiveChannels.encode(
              {stream(204).id: SavedLiveKey.of(stream(205))}),
          AppConstants.mainViewerId);
      await update(_rows());
      expect(favourites(), ['[JAPAN] フジテレビ']);
      expect(keys()[stream(204).id], SavedLiveKey.of(stream(204)),
          reason: 'the line itself agrees with this build\'s identity');
    });

    test('a cold start loads the saved order before it checks it', () async {
      await manager.setChannelOrder('p', 'JAPAN', [
        for (final n in [202, 206, 201, 203, 204, 205]) stream(n).id
      ]);
      await manager.toggleChannelHidden(stream(206));
      final s = manager.editorSession('p')!;
      await s.saveEdits(PlaylistEdits(names: {stream(203).rawId: 'TV Tokyo'}));
      await settle();
      await write(_rows(above: [('CNN', 100, 'NEWS')]));
      // The app starts again with no saved copy (Transfer / Restore clear
      // it, so can the system): it downloads the provider's new file first.
      for (final f in temp.listSync()) {
        final name = f.uri.pathSegments.last;
        if (name.endsWith('.m3u') || name.startsWith('catalog.db')) continue;
        f.deleteSync(recursive: true);
      }
      final again = PlaylistManager(storage, catalog);
      addTearDown(again.dispose);
      await again.init();
      await settle();
      final names = [
        for (final c in again.visibleChannels(
            playlistId: 'p', groupTitle: 'JAPAN', category: 'tv'))
          c.name
      ];
      expect(names, [
        '[JAPAN] TBS',
        '[JAPAN] テレビ朝日',
        'TV Tokyo',
        '[JAPAN] フジテレビ',
        '[JAPAN] 日テレNEWS24',
      ]);
    });

    test("a profile switch never saves one profile's layer as another's",
        () async {
      // Playlist q's backups name p's lines; each profile has its own.
      final qList = File('${temp.path}/q.m3u');
      await qList.writeAsString([
        '#EXTM3U',
        '#EXTINF:-1 tvg-id="bbc" group-title="UK",BBC One',
        'http://y/live/u/pw/901.ts',
        '',
      ].join('\n'));
      await manager.addPlaylist(PlaylistProfile(
          id: 'q',
          name: 'Other',
          mode: 'm3u',
          m3uUrl: Uri.file(qList.path).toString(),
          sortOrder: 1,
          createdAt: DateTime(2026)));
      await manager.loadPlaylist('q');
      final q = manager.editorSession('q')!;
      await q.saveEdits(PlaylistEdits(fallbacks: {
        'bbc': [stream(202).id],
      }));
      final mainLayer = storage.getPlaylistEditsJson('q');
      // Wife: her own favourite on p (テレ東: its line id is the one Main's
      // backup will name after the move), her own (empty) layer on q.
      await storage.setActiveViewerId('wife');
      manager.applyActiveViewer();
      await manager.toggleFavorite(stream(203));
      await storage.setActiveViewerId(AppConstants.mainViewerId);
      manager.applyActiveViewer();
      // p's file moves while Main is on; Wife looks after.
      await update(_rows(above: [('CNN', 100, 'NEWS')]));
      expect(q.edits.fallbacks['bbc'], [stream(202).id]);
      final mainAfter = storage.getPlaylistEditsJson('q');
      await storage.setActiveViewerId('wife');
      manager.applyActiveViewer();
      await settle();
      expect(favourites(), ['[JAPAN] テレ東'], reason: 'hers followed');
      expect(q.edits.fallbacks, isEmpty, reason: 'her layer, not Main\'s');
      expect(storage.getPlaylistEditsJson('q') ?? '', isNot(contains('bbc')));
      await storage.setActiveViewerId(AppConstants.mainViewerId);
      expect(storage.getPlaylistEditsJson('q'), mainAfter);
      expect(mainAfter, isNot(mainLayer), reason: "Main's backup followed");
    });

    test('a channel the provider removed takes its saved state with it',
        () async {
      await manager.setChannelOrder('p', 'JAPAN', [
        for (final n in [202, 206, 201, 203, 204, 205]) stream(n).id
      ]);
      final s = manager.editorSession('p')!;
      await s.saveEdits(PlaylistEdits(names: {
        stream(203).rawId: 'TV Tokyo',
        stream(204).rawId: 'Fuji',
      }));
      await settle();
      final rows = _rows();
      final at = rows.indexOf('http://x/live/u/pw/203.ts');
      // テレ東 is gone: フジテレビ and the lines below move up one.
      await update([...rows.sublist(0, at - 1), ...rows.sublist(at + 1)]);
      expect(
          japan(),
          [
            '[JAPAN] TBS',
            '[JAPAN] TBS NEWS DIG',
            '[JAPAN] テレビ朝日',
            'Fuji',
            '[JAPAN] 日テレNEWS24',
          ],
          reason: 'TV Tokyo on no other channel; Fuji keeps its own name');
      // It comes back: its rename and its place with it.
      await update(rows);
      expect(japan(), [
        '[JAPAN] TBS',
        '[JAPAN] TBS NEWS DIG',
        '[JAPAN] テレビ朝日',
        'TV Tokyo',
        'Fuji',
        '[JAPAN] 日テレNEWS24',
      ]);
    });

    test('a same-named copy that moved keeps its hide', () async {
      List<String> withCopies({bool cnn = false}) => [
            ..._rows(above: [if (cnn) ('CNN', 100, 'NEWS')]),
            '#EXTINF:-1 tvg-id="" group-title="JAPAN",[JAPAN] NHK',
            'http://x/live/u/pw/301.ts',
            '#EXTINF:-1 tvg-id="" group-title="JAPAN",[JAPAN] NHK',
            'http://x/live/u/pw/302.ts',
          ];
      await update(withCopies());
      await manager.toggleChannelHidden(stream(302));
      await update(withCopies(cnn: true));
      final s = manager.editorSession('p')!;
      expect(s.isLiveHidden(stream(302).rawId), isTrue);
      expect(s.isLiveHidden(stream(301).rawId), isFalse);
    });

    test("a device's first check after the update waits for a download",
        () async {
      // Another device on this build, already on the provider's next file,
      // starred フジテレビ there (ch_6) and synced it with its identity. This
      // device still has the old file saved and never checked on this build.
      final fuji = SavedLiveKey.of(stream(204));
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('${AppConstants.keySavedLiveGen}_p');
      await prefs.remove('${AppConstants.keyLiveListGen}_p');
      await storage.setFavorites({'p::ch_6'});
      final keyed = SavedLiveChannels.encode({'p::ch_6': fuji});
      await storage.setSavedLiveKeys(keyed, AppConstants.mainViewerId);
      await storage.setSavedLineKeys(keyed, AppConstants.mainViewerId);
      final again = PlaylistManager(storage, catalog);
      addTearDown(again.dispose);
      await again.init();
      await settle();
      expect(storage.getFavorites(), {'p::ch_6'},
          reason: 'its saved copy (ch_6 = 日テレNEWS24 there) moves nothing');
      // Its first download is the file the other device chose on.
      await write(_rows(above: [('CNN', 100, 'NEWS')]));
      await again.loadPlaylist('p');
      await settle();
      expect([for (final c in again.orderedFavoriteLiveChannels()) c.name],
          ['[JAPAN] フジテレビ']);
    });

    test("a first check on this device's own download follows", () async {
      // Updated with no saved copy: it downloads the provider's next file
      // before its first check. Another device on the old file starred
      // フジテレビ (ch_5 there) and synced it with its identity.
      final fuji = SavedLiveKey.of(stream(204));
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('${AppConstants.keySavedLiveGen}_p');
      await prefs.remove('${AppConstants.keyLiveListGen}_p');
      await storage.setFavorites({'p::ch_5'});
      final keyed = SavedLiveChannels.encode({'p::ch_5': fuji});
      await storage.setSavedLiveKeys(keyed, AppConstants.mainViewerId);
      await storage.setSavedLineKeys(keyed, AppConstants.mainViewerId);
      await write(_rows(above: [('CNN', 100, 'NEWS')]));
      for (final f in temp.listSync()) {
        final name = f.uri.pathSegments.last;
        if (name.endsWith('.m3u') || name.startsWith('catalog.db')) continue;
        f.deleteSync(recursive: true);
      }
      final again = PlaylistManager(storage, catalog);
      addTearDown(again.dispose);
      await again.init();
      await settle();
      expect([for (final c in again.orderedFavoriteLiveChannels()) c.name],
          ['[JAPAN] フジテレビ']);
    });

    test('a line whose channel was only renamed keeps it', () async {
      await manager.toggleFavorite(stream(202));
      final rows = _rows();
      final at =
          rows.indexOf('#EXTINF:-1 tvg-id="" group-title="JAPAN",[JAPAN] TBS');
      rows[at] = '#EXTINF:-1 tvg-id="" group-title="JAPAN",TBS HD';
      await update(rows);
      expect(favourites(), ['TBS HD']);
      expect(keys()[stream(202).id]?.name, 'TBS HD');
    });
  });
}
