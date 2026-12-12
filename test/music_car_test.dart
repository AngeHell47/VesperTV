// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nox_iptv/services/music/music_car.dart';
import 'package:nox_iptv/services/music/music_engine.dart';
import 'package:nox_iptv/services/music/music_home.dart';
import 'package:nox_iptv/services/music/music_library.dart';
import 'package:nox_iptv/services/music/music_models.dart';
import 'package:nox_iptv/services/music/music_player.dart';
import 'package:nox_iptv/services/music/ytm_client.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// V-Musik in Android Auto (MusicCar.kt <-> MusicCar): the car's lists,
/// its search, "play X", and a queue already playing taken over.

MusicTrack song(String id, {bool video = false}) => MusicTrack(
    videoId: id.padRight(11, '_'),
    title: 'Song $id',
    artists: const [MusicArtistRef('Artist')],
    duration: const Duration(seconds: 200),
    thumbnail: 'https://lh3.googleusercontent.com/$id=w120-h120-l90-rj',
    isVideo: video);

/// Mirrors the queue like Android's player, and can hold one before the
/// player starts (the car played with the app closed).
class NativeEngine implements MusicEngine, MusicNativeQueue {
  final calls = <String>[];
  final _events = StreamController<MusicEngineEvent>.broadcast(sync: true);
  MusicNativeState? native;

  @override
  Stream<MusicEngineEvent> get events => _events.stream;

  @override
  Future<MusicNativeState?> nativeQueue() async => native;

  @override
  Future<void> setQueue(List<MusicTrack> s, int i,
          {Duration position = Duration.zero, bool play = true}) async =>
      calls.add('setQueue ${s.length} $i');

  @override
  Future<void> insert(int i, List<MusicTrack> s) async =>
      calls.add('insert $i ${s.length}');

  @override
  Future<void> remove(int from, int to) async => calls.add('remove');

  @override
  Future<void> move(int from, int to) async => calls.add('move');

  @override
  Future<void> skipTo(int i, {Duration position = Duration.zero}) async =>
      calls.add('skipTo $i');

  @override
  Future<void> play() async => calls.add('play');

  @override
  Future<void> pause() async => calls.add('pause');

  @override
  Future<void> seek(Duration p) async => calls.add('seek');

  @override
  Future<void> retry() async => calls.add('retry');

  @override
  Future<void> setRepeat(MusicRepeat m) async => calls.add('repeat ${m.name}');

  @override
  Future<void> setLevelling(bool on) async {}

  @override
  Future<void> setPauseAtEnd(bool on) async {}

  @override
  Future<void> stop() async => calls.add('stop');
}

class FakeYtm extends YtmClient {
  FakeYtm() : super(client: MockClient((_) async => http.Response('', 500)));

  final asked = <String>[];
  MusicSearchResults results = const MusicSearchResults();
  final pages = <String, MusicPage>{};

  @override
  Future<MusicRadio> radio(String videoId,
      {String? playlistId, String? params}) async {
    asked.add('radio $videoId');
    return MusicRadio([
      MusicTrack(videoId: videoId, title: 'Seed'),
      song('r1'),
      song('r2'),
    ], continuation: 'more');
  }

  @override
  Future<MusicRadio> radioMore(String continuation,
          {String? playlistId}) async =>
      const MusicRadio([]);

  @override
  Future<MusicSearchResults> search(String query) async {
    asked.add('search $query');
    return results;
  }

  @override
  Future<MusicPage> page(String id, {String? params}) async {
    asked.add('page $id');
    final found = pages[id];
    if (found == null) throw const MusicUnavailable('no page');
    return found;
  }
}

class FakeHome extends MusicHome {
  FakeHome() : super(ytm: FakeYtm());

  MusicHomeData data = const MusicHomeData();

  @override
  Future<MusicHomeData> load(
          {bool refresh = false, bool waitForPicks = false}) async =>
      data;
}

void main() {
  late NativeEngine engine;
  late FakeYtm ytm;
  late FakeHome home;
  late StorageService storage;
  late MusicLibrary library;
  late MusicPlayer player;
  late MusicCar car;
  var kids = false;
  var account = <MusicCollection>[];

  MusicCar newCar() => MusicCar(
      player: player,
      library: () => library,
      ytm: ytm,
      home: home,
      accountPlaylists: () async => account,
      kids: () => kids);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    storage = StorageService();
    await storage.init();
    library = MusicLibrary(storage);
    engine = NativeEngine();
    ytm = FakeYtm();
    home = FakeHome();
    kids = false;
    account = [];
    player = MusicPlayer(
        engine: () => engine,
        ytm: ytm,
        library: () => library,
        storage: () => storage);
    car = newCar();
  });

  tearDown(() => player.debugReset());

  String id(String s) => song(s).videoId;

  test('song ids come back whole, also from lists whose ids hold a bar', () {
    for (final list in ['quick', 'p|pabc', 'c|VLPLxyz', 'search']) {
      final back =
          MusicCarSongId.parse(MusicCarSongId(list, 7, 'dQw4w9WgXcQ').id)!;
      expect((back.list, back.index, back.videoId), (list, 7, 'dQw4w9WgXcQ'));
    }
    for (final bad in [
      'quick',
      's|',
      's|quick',
      's|quick|x|dQw4w9WgXcQ',
      's|quick|3|',
      'p|pabc',
    ]) {
      expect(MusicCarSongId.parse(bad), isNull, reason: bad);
    }
  });

  test('the car opens on four tabs', () async {
    final tabs = await car.children('root');
    expect(tabs.map((t) => t.id), ['quick', 'liked', 'lists', 'recent']);
    expect(tabs.map((t) => t.title),
        ['Quick picks', 'Liked songs', 'Playlists', 'Recent']);
    expect(tabs.any((t) => t.playable), isFalse);
  });

  test('what the car gets for a row (MusicCar.kt reads these keys)', () async {
    await library.setLiked(song('a'), true);
    final rows = await car.handle(const MethodCall('children', 'liked'));
    expect(rows, [
      {
        'id': 's|liked|0|${id('a')}',
        'title': 'Song a',
        'subtitle': 'Artist',
        'art': 'https://lh3.googleusercontent.com/a=w300-h300-l90-rj',
        'playable': true,
      }
    ]);
    expect(await car.handle(const MethodCall('children', 'nowhere')), []);
  });

  test('a kids profile gets no music videos in the car', () async {
    await library.setLiked(song('a'), true);
    await library.setLiked(song('v', video: true), true);
    kids = true;
    final rows = await car.children('liked');
    expect(rows.map((r) => r.title), ['Song a']);
  });

  test('a long playlist stops at 100 rows', () async {
    final list = await library.createPlaylist('Road trip',
        songs: [for (var i = 0; i < 150; i++) song('s$i')]);
    final rows = await car.children('p|${list.id}');
    expect(rows.length, MusicCar.maxRows);
    expect(rows.last.id, 's|p|${list.id}|99|${id('s99')}');
  });

  test('a liked song plays the list from it', () async {
    for (final s in ['a', 'b', 'c']) {
      await library.setLiked(song(s), true);
    }
    final rows = await car.children('liked');
    expect(await car.play(id: rows[1].id), isTrue);
    expect(player.queue, library.liked);
    expect(player.current, library.liked[1]);
    expect(player.from, 'Liked songs');
    expect(engine.calls.first, 'setQueue 3 1');
  });

  test('a quick pick plays that song and its radio', () async {
    home.data = MusicHomeData(quickPicks: [song('q1'), song('q2')]);
    final rows = await car.children('quick');
    await car.play(id: rows[1].id);
    await pumpEventQueue();
    expect(player.current?.videoId, id('q2'));
    expect(engine.calls.first, 'setQueue 1 0');
    expect(ytm.asked, contains('radio ${id('q2')}'));
  });

  test('nothing played yet: the Quick picks tab has new songs', () async {
    home.data = MusicHomeData(youtube: [
      const MusicShelf('Moods', [
        MusicCollection(
            id: 'm', kind: MusicCollectionKind.mood, title: 'Chill'),
      ]),
      MusicShelf('New songs', [for (var i = 0; i < 6; i++) song('n$i')]),
    ]);
    final rows = await car.children('quick');
    expect(rows.map((r) => r.title).first, 'Song n0');
    expect(rows.length, 6);
  });

  test(
      'a song listed by the other Dart (the app opened or closed): '
      'listed again here, then played', () async {
    for (final s in ['a', 'b']) {
      await library.setLiked(song(s), true);
    }
    final rows = await car.children('liked');
    final other = newCar();
    expect(other.debugList('liked'), isNull);
    expect(await other.play(id: rows[1].id), isTrue);
    expect(player.current, library.liked[1]);
  });

  test('a song no list holds any more: played with its radio', () async {
    expect(await car.play(id: 's|search|4|${id('z')}'), isTrue);
    expect(ytm.asked, contains('radio ${id('z')}'));
    expect(player.current?.videoId, id('z'));
  });

  test('search: the top song first, each song once', () async {
    ytm.results = MusicSearchResults(
        top: song('t'),
        topTracks: [song('t'), song('u')],
        songs: [song('u'), song('v')]);
    final rows = await car.searchSongs(' words ');
    expect(ytm.asked, ['search words']);
    expect(rows.map((r) => r.title), ['Song t', 'Song u', 'Song v']);
    await car.play(id: rows[2].id);
    expect(player.current?.videoId, id('v'));
    expect(engine.calls.first, 'setQueue 1 0', reason: 'the song + its radio');
  });

  test('"play X" by voice: a song, an album, an artist\'s mix', () async {
    ytm.results = MusicSearchResults(top: song('t'));
    expect(await car.play(query: 'a song'), isTrue);
    expect(player.current?.videoId, id('t'));

    ytm.results = const MusicSearchResults(
        top: MusicCollection(
            id: 'MPREb_x', kind: MusicCollectionKind.album, title: 'Album'));
    ytm.pages['MPREb_x'] = MusicPage(
        id: 'MPREb_x', title: 'An album', tracks: [song('x1'), song('x2')]);
    expect(await car.play(query: 'an album'), isTrue);
    expect(player.queue.map((t) => t.videoId), [id('x1'), id('x2')]);
    expect(player.from, 'An album');

    ytm.results = const MusicSearchResults(
        top: MusicCollection(
            id: 'UCband', kind: MusicCollectionKind.artist, title: 'Band'));
    ytm.pages['UCband'] = const MusicPage(
        id: 'UCband',
        title: 'Band',
        radio: MusicWatch('RDEMband', videoId: 'seed_______'));
    expect(await car.play(query: 'band'), isTrue);
    expect(player.from, 'Band mix');
    expect(ytm.asked, contains('radio seed_______'));

    ytm.results = const MusicSearchResults();
    expect(await car.play(query: 'nothing at all'), isFalse);
  });

  test('Play with nothing loaded: V-Musik\'s last queue', () async {
    await player.playList([song('a'), song('b')], start: 1);
    await player.saveNow();
    player.debugReset();
    engine.calls.clear();
    expect(await car.play(query: ''), isTrue);
    expect(engine.calls.first, 'setQueue 2 1');
    expect(player.current?.videoId, id('b'));
  });

  test('Playlists: V-Musik\'s own, then saved and account playlists', () async {
    final mine = await library
        .createPlaylist('Road trip', songs: [song('a'), song('b')]);
    account = const [
      MusicCollection(
          id: 'VLPLacc', kind: MusicCollectionKind.playlist, title: 'Mix'),
      MusicCollection(
          id: 'UCx', kind: MusicCollectionKind.artist, title: 'An artist'),
    ];
    final rows = await car.children('lists');
    expect(rows.map((r) => r.id), ['p|${mine.id}', 'c|VLPLacc']);
    expect(rows.first.subtitle, '2 songs');
    expect(rows.any((r) => r.playable), isFalse);

    ytm.pages['VLPLacc'] = const MusicPage(
        id: 'VLPLacc',
        title: 'Account mix',
        thumbnail: 'https://lh3.googleusercontent.com/cover',
        tracks: [MusicTrack(videoId: 'm1_________', title: 'M1')]);
    final songs = await car.children('c|VLPLacc');
    expect(songs.single.id, 's|c|VLPLacc|0|m1_________');
    expect(songs.single.art, 'https://lh3.googleusercontent.com/cover',
        reason: "an album's songs take its cover");
    await car.play(id: songs.single.id);
    expect(player.from, 'Account mix');
  });

  group('a queue already playing', () {
    test('is taken over as it is, never sent again', () async {
      engine.native = MusicNativeState(
          songs: [song('a'), song('b'), song('c')],
          index: 1,
          position: const Duration(seconds: 42),
          playing: true,
          playWhenReady: true,
          repeat: MusicRepeat.all);
      expect(await player.adoptNative(), isTrue);
      expect(player.queue.map((t) => t.videoId), [id('a'), id('b'), id('c')]);
      expect(player.index, 1);
      expect(player.playing, isTrue);
      expect(player.repeat, MusicRepeat.all);
      expect(engine.calls.where((c) => c.startsWith('setQueue')), isEmpty,
          reason: 'sent again, the song restarted');
      await player.pause();
      expect(engine.calls, contains('pause'),
          reason: 'the player holds the queue: the controls reach it');
    });

    test('the saved queue fills in what the player keeps not', () async {
      await player.playList([song('a'), song('b')]);
      await player.saveNow();
      player.debugReset();
      engine.native = MusicNativeState(songs: [
        MusicTrack(videoId: id('a'), title: 'Song a'),
        MusicTrack(videoId: id('b'), title: 'Song b'),
      ], index: 0, playing: true, playWhenReady: true);
      expect(await player.adoptNative(), isTrue);
      expect(player.queue.first.duration, const Duration(seconds: 200));
    });

    test('nothing playing there: nothing taken over', () async {
      expect(await player.adoptNative(), isFalse);
      expect(player.active, isFalse);
    });

    test("read from Android's queue", () {
      final state = MusicNativeState.fromAndroid({
        'kind': 'queue',
        'index': 5,
        'positionMs': 1500,
        'durationMs': 200000,
        'playing': false,
        'playWhenReady': true,
        'state': 2,
        'repeat': 1,
        'songs': [
          {
            'id': 'aaaaaaaaaaa',
            'title': 'A',
            'artist': 'X, Y',
            'art': 'https://lh3.googleusercontent.com/a=w544-h544'
          },
          {'title': 'no id'},
          {'id': 'bbbbbbbbbbb'},
        ],
      })!;
      expect(state.songs.map((t) => t.videoId), ['aaaaaaaaaaa', 'bbbbbbbbbbb']);
      expect(state.index, 1, reason: 'kept inside the queue');
      expect(state.buffering, isTrue);
      expect(state.repeat, MusicRepeat.one);
      expect(state.position, const Duration(milliseconds: 1500));
      expect(state.songs.first.artistLine, 'X, Y');
      expect(state.songs.first.thumbnailAt(300),
          'https://lh3.googleusercontent.com/a=w300-h300');
      expect(MusicNativeState.fromAndroid(null), isNull);
      expect(MusicNativeState.fromAndroid({'songs': const []}), isNull);
    });
  });
}
