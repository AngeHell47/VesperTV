import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:nox_iptv/models/viewer_profile.dart';
import 'package:nox_iptv/services/music/music_catalog.dart';
import 'package:nox_iptv/services/music/music_models.dart';
import 'package:nox_iptv/services/music/music_proof.dart';
import 'package:nox_iptv/services/music/music_server_catalog.dart';
import 'package:nox_iptv/services/music/music_wire.dart';
import 'package:nox_iptv/services/music_server/music_server.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/services/youtube_streams.dart' show MusicAudioStream;
import 'package:shared_preferences/shared_preferences.dart';

/// V-Musik server (owner, 2026-12-06: "use this box as a V-Musik server.
/// That gives them a login?"): the box answers an iPhone's V-Musik as a
/// Jellyfin-style server; dev-notes/vmusik-server.md.
const _song = MusicTrack(
  videoId: 'abcdefghijk',
  title: 'First Song',
  artists: [MusicArtistRef('Some Artist', 'UCartist')],
  album: 'An Album',
  albumId: 'MPREb_album',
  duration: Duration(seconds: 215),
  thumbnail: 'https://img.example/song=w226-h226',
);

const _video =
    MusicTrack(videoId: 'videoididxx', title: 'A Video', isVideo: true);

class _Catalog implements MusicCatalog {
  _Catalog(this.profile);

  final String profile;
  final calls = <String>[];
  final liked = <String>[];

  @override
  bool get signedIn => profile == 'main';

  @override
  Future<List<MusicShelf>> home() async {
    calls.add('home');
    return [
      const MusicShelf('Quick picks', [_song, _video]),
      const MusicShelf('Albums for you', [
        MusicCollection(
            id: 'MPREb_album',
            kind: MusicCollectionKind.album,
            title: 'An Album',
            subtitle: 'Album • 2013'),
      ]),
    ];
  }

  @override
  Future<MusicPage> page(String id, {String? params}) async {
    calls.add('page $id');
    return MusicPage(
      id: id,
      title: 'An Album',
      kind: MusicCollectionKind.album,
      artists: const [MusicArtistRef('Some Artist', 'UCartist')],
      tracks: const [_song],
      continuation: 'next-songs',
      radio: const MusicWatch('RDAMPL123', params: 'p1'),
    );
  }

  @override
  Future<({List<MusicTrack> tracks, String? continuation})> more(
      String continuation,
      {MusicPage? page}) async {
    calls.add('more $continuation ${page?.id}');
    return (tracks: const [_video], continuation: null);
  }

  @override
  Future<MusicSearchResults> search(String query) async {
    calls.add('search $query');
    return const MusicSearchResults(
      top: MusicCollection(
          id: 'UCartist', kind: MusicCollectionKind.artist, title: 'Artist'),
      songs: [_song],
      filters: [(label: 'Songs', params: 'EgWK')],
    );
  }

  @override
  Future<MusicSearchResults> searchFiltered(String query, String params) async {
    calls.add('filtered $query $params');
    return const MusicSearchResults(songs: [_song]);
  }

  @override
  Future<MusicRadio> radio(String videoId,
      {String? playlistId, String? params}) async {
    calls.add('radio $videoId $playlistId');
    return const MusicRadio([_song, _video],
        continuation: 'more-radio', playlistId: 'RDAMVMabc', paired: true);
  }

  @override
  Future<MusicRadio> radioMore(String continuation,
      {String? playlistId}) async {
    calls.add('radioMore $continuation $playlistId');
    return const MusicRadio([_video]);
  }

  @override
  Future<({String text, String? source})?> lyrics(String videoId) async =>
      videoId == _song.videoId ? (text: 'la la', source: 'Source') : null;

  @override
  Future<void> rate(String videoId, {required bool like}) async {
    if (like) liked.add(videoId);
  }

  @override
  Future<List<MusicShelf>> charts({String? country}) async {
    calls.add('charts ${country ?? '-'}');
    return const [];
  }
  @override
  Future<List<MusicShelf>> newReleases() async =>
      throw const MusicUnavailable('down');
  @override
  Future<List<MusicCollection>> moods() async => const [];
  @override
  Future<List<MusicTrack>> searchSongs(String query) async => const [_song];
  @override
  Future<({List<String> words, List<Object> items})> suggestions(
          String input) async =>
      (words: ['first song'], items: <Object>[_song]);
  @override
  Future<List<Object>> library(String browseId, {int pages = 3}) async =>
      const [_song];
  @override
  Future<String?> createPlaylist(String title, List<String> videoIds,
          {String description = ''}) async =>
      'PLnew';
  @override
  Future<void> addToPlaylist(String playlistId, List<String> videoIds) async {}
  @override
  Future<void> addToHistory(String videoId) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late HttpServer upstream;
  late StorageService storage;
  late MusicServer server;
  late Map<String, _Catalog> catalogs;
  var forgotten = <String>[];
  var upstreamHits = <String>[];
  var segmentStatus = 200;

  final profiles = [
    ViewerProfile(
        id: 'main',
        name: 'Main',
        colorIndex: 0,
        isRestricted: false,
        createdAt: DateTime(2026)),
    ViewerProfile(
        id: 'kid1',
        name: 'Emma',
        colorIndex: 1,
        isRestricted: true,
        createdAt: DateTime(2026)),
  ];

  setUp(() async {
    HttpOverrides.global = null; // the test binding fakes HTTP otherwise
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('vespertv/music_server'), (_) async => true);
    storage = StorageService();
    await storage.init();
    forgotten = [];
    upstreamHits = [];
    segmentStatus = 200;
    // The music's own server: one media playlist, its pieces.
    upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    upstream.listen((r) async {
      upstreamHits.add(r.uri.path);
      if (r.uri.path.endsWith('.m3u8')) {
        r.response.write('#EXTM3U\n#EXT-X-TARGETDURATION:7\n'
            '#EXTINF:7,\nseg-0.ts\n'
            '#EXTINF:7,\nhttp://127.0.0.1:${upstream.port}/abs/seg-1.ts\n'
            '#EXT-X-ENDLIST\n');
      } else {
        r.response.statusCode = segmentStatus;
        r.response.headers.contentType = ContentType('video', 'mp2t');
        r.response.add(utf8.encode('piece ${r.uri.path}'));
      }
      await r.response.close();
    });
    catalogs = {};
    server = MusicServer(
      storage: storage,
      profiles: () => profiles,
      catalogFor: (id) => catalogs.putIfAbsent(id, () => _Catalog(id)),
      audio: (id) async => MusicAudioStream(
        playlist:
            Uri.parse('http://127.0.0.1:${upstream.port}/hls/$id/index.m3u8'),
        until: DateTime.now().add(const Duration(hours: 5)),
        gainDb: -3.5,
        duration: const Duration(seconds: 215),
      ),
      forgetAudio: forgotten.add,
      deviceName: () async => 'Homatics',
      defaultPort: 0,
    );
    await server.load();
    await server.setOn(true);
  });

  tearDown(() async {
    await server.setOn(false);
    await upstream.close(force: true);
  });

  String base() => 'http://127.0.0.1:${server.port}';

  Future<String> signIn(String user, String password) async {
    final r = await http.post(Uri.parse('${base()}/Users/AuthenticateByName'),
        headers: {
          'content-type': 'application/json',
          'x-emby-authorization':
              'MediaBrowser Client="VesperTV", Device="iPhone", DeviceId="x"',
        },
        body: jsonEncode({'Username': user, 'Pw': password}));
    expect(r.statusCode, 200, reason: r.body);
    return (jsonDecode(r.body) as Map)['AccessToken'] as String;
  }

  test('answers as a Jellyfin server to anyone, music only signed in',
      () async {
    final info = jsonDecode(
            (await http.get(Uri.parse('${base()}/System/Info/Public'))).body)
        as Map;
    expect(info['ProductName'], 'Jellyfin Server');
    expect(info['ServerName'], 'V-Musik (Homatics)');
    expect(info['VesperMusic'], 1);
    expect(info['Id'], server.serverId);
    expect(
        (await http.get(Uri.parse('${base()}/VesperMusic/v1/home'))).statusCode,
        401);
  });

  test('each profile is a login; a wrong password is refused', () async {
    final pw = server.passwordFor('main');
    expect(pw, matches(RegExp(r'^[a-z2-9]{4}-[a-z2-9]{4}$')));
    final wrong = await http.post(
        Uri.parse('${base()}/Users/AuthenticateByName'),
        body: jsonEncode({'Username': 'Main', 'Pw': 'nope'}));
    expect(wrong.statusCode, 401);
    final token = await signIn('main', pw); // any case
    final views = jsonDecode((await http.get(Uri.parse('${base()}/UserViews'),
            headers: {'x-emby-token': token}))
        .body) as Map;
    expect((views['Items'] as List).single['CollectionType'], 'music');
    expect(server.devicesOf('main'), ['iPhone']);
    // A new password signs the old devices out.
    await server.newPassword('main');
    expect(
        (await http.get(Uri.parse('${base()}/UserViews'),
                headers: {'x-emby-token': token}))
            .statusCode,
        401);
  });

  test('ten wrong passwords pause that address', () async {
    server.passwordFor('main');
    for (var i = 0; i < 10; i++) {
      await http.post(Uri.parse('${base()}/Users/AuthenticateByName'),
          body: jsonEncode({'Username': 'Main', 'Pw': 'x$i'}));
    }
    final r = await http.post(Uri.parse('${base()}/Users/AuthenticateByName'),
        body:
            jsonEncode({'Username': 'Main', 'Pw': server.passwordFor('main')}));
    expect(r.statusCode, 429);
  });

  test('a sign-in with a huge body is refused before it is read', () async {
    // The box stops reading and closes: the client sees a 413 or, still
    // sending, a closed connection. Never a sign-in.
    try {
      final r = await http.post(Uri.parse('${base()}/Users/AuthenticateByName'),
          body: 'x' * (200 * 1024));
      expect(r.statusCode, 413);
    } on http.ClientException {
      // Closed before the answer: refused all the same.
    }
    // The box still answers the next one.
    final info = await http.get(Uri.parse('${base()}/System/Info/Public'));
    expect(info.statusCode, 200);
  });

  test('wrong passwords sent together still hit the limit', () async {
    server.passwordFor('main');
    final answers = await Future.wait([
      for (var i = 0; i < 16; i++)
        http.post(Uri.parse('${base()}/Users/AuthenticateByName'),
            body: jsonEncode({'Username': 'Main', 'Pw': 'x$i'})),
    ]);
    expect(answers.where((r) => r.statusCode == 429), isNotEmpty);
    expect(answers.where((r) => r.statusCode == 401).length,
        lessThanOrEqualTo(10));
  });

  test('each profile keeps its newest 10 sign-ins', () async {
    final pw = server.passwordFor('main');
    for (var i = 0; i < 12; i++) {
      await signIn('Main', pw);
    }
    expect(server.devicesOf('main'), hasLength(10));
  });

  test('the box never names the music service in what Apple shows', () {
    expect(MusicWire.neutral('Playlist • YouTube Music • 50 songs'),
        'Playlist • 50 songs');
    expect(MusicWire.neutral('YouTube Music'), isNull);
    expect(MusicWire.neutral('Album • Daft Punk • 2001'),
        'Album • Daft Punk • 2001');
    final card = MusicWire.collection(const MusicCollection(
        id: 'RDCLAK',
        kind: MusicCollectionKind.playlist,
        title: 'Hits',
        subtitle: 'Playlist · YouTube Music'));
    expect(card['s'], 'Playlist');
    final song = MusicWire.track(const MusicTrack(
        videoId: 'abcdefghijk',
        title: 'Song',
        artists: [MusicArtistRef('YouTube Music'), MusicArtistRef('Artist')]));
    expect((song['a'] as List).single, {'n': 'Artist'});
  });

  test('the phone side reads every V-Musik answer back', () async {
    final token = await signIn('Main', server.passwordFor('main'));
    final music = ServerMusicCatalog(base: base(), token: token);
    final home = await music.home();
    expect(home.map((s) => s.title), ['Quick picks', 'Albums for you']);
    expect(home.first.items, [_song, _video]);
    final song = home.first.items.first as MusicTrack;
    expect(song.artists.single.id, 'UCartist');
    expect(song.duration, const Duration(seconds: 215));
    expect((home.first.items[1] as MusicTrack).isVideo, isTrue);
    expect((home[1].items.single as MusicCollection).kind,
        MusicCollectionKind.album);
    expect(music.signedIn, isTrue);

    final page = await music.page('MPREb_album');
    expect(page.tracks, [_song]);
    expect(page.radio!.playlistId, 'RDAMPL123');
    final more = await music.more(page.continuation!, page: page);
    expect(more.tracks, [_video]);
    expect(catalogs['main']!.calls, contains('more next-songs MPREb_album'));

    final found = await music.search('first');
    expect((found.top as MusicCollection).id, 'UCartist');
    expect(found.filters.single.label, 'Songs');
    expect((await music.searchFiltered('first', 'EgWK')).songs, [_song]);

    final radio = await music.radio('abcdefghijk', playlistId: 'RDX');
    expect(radio.tracks, [_song, _video]);
    expect(radio.paired, isTrue);
    expect((await music.radioMore('more-radio')).tracks, [_video]);

    expect((await music.lyrics('abcdefghijk'))!.text, 'la la');
    expect(await music.lyrics('videoididxx'), isNull);
    expect((await music.suggestions('fir')).words, ['first song']);
    expect(await music.library('FEmusic_liked_albums'), [_song]);
    expect(await music.createPlaylist('Mine', ['abcdefghijk']), 'PLnew');
    await music.rate('abcdefghijk', like: true);
    expect(catalogs['main']!.liked, ['abcdefghijk']);
    await expectLater(music.newReleases(), throwsA(isA<MusicUnavailable>()));

    // Personalize on Apple: a picked country's charts come through the box;
    // anything but a two-letter code is the box's own charts.
    await music.charts(country: 'FR');
    await music.charts();
    expect(catalogs['main']!.calls.where((c) => c.startsWith('charts')),
        ['charts FR', 'charts -']);
  });

  test('each login gets its own profile\'s music', () async {
    final kid = await signIn('Emma', server.passwordFor('kid1'));
    final music = ServerMusicCatalog(base: base(), token: kid);
    await music.home();
    expect(catalogs.keys, ['kid1']);
    expect(music.signedIn, isFalse);
    final info = (await music.info())!;
    expect(info['kids'], isTrue);
    // Where else the box answers (home network, Tailscale), with its port:
    // the iPhone keeps them as its second address.
    expect(info['addrs'], isA<List>());
    for (final a in info['addrs'] as List) {
      expect(a, startsWith('http://'));
      expect(a, endsWith(':${server.port}'));
    }
  });

  // Julius / The Spartan's review (2026-12-07): the iPhone uses another
  // address only once it proves to be this box, never sending the sign-in.
  test('the box proves it issued a sign-in, without being sent it', () async {
    final token = await signIn('Main', server.passwordFor('main'));
    Future<http.Response> prove(String n, String t) =>
        http.get(Uri.parse('${base()}/VesperMusic/v1/prove')
            .replace(queryParameters: {'n': n, 't': t}));
    final nonce = MusicProof.newNonce();
    final ok = await prove(nonce, MusicProof.lookup(token, nonce));
    expect(ok.statusCode, 200);
    final json = jsonDecode(ok.body) as Map;
    expect(json['id'], server.serverId);
    expect(json['p'], MusicProof.answer(token, nonce, server.serverId));
    // A sign-in it never gave: nothing.
    expect((await prove(nonce, MusicProof.lookup('other', nonce))).statusCode,
        403);
    // A lookup made for another nonce finds nothing either.
    expect(
        (await prove(nonce, MusicProof.lookup(token, MusicProof.newNonce())))
            .statusCode,
        403);
    expect((await prove('short', MusicProof.lookup(token, 'short'))).statusCode,
        400);
    // The new info says so (v2).
    final music = ServerMusicCatalog(base: base(), token: token);
    expect((await music.info())!['v'], 2);
    // 20 asks a minute from one address.
    var limited = false;
    for (var i = 0; i < 25 && !limited; i++) {
      limited =
          (await prove(nonce, MusicProof.lookup(token, nonce))).statusCode ==
              HttpStatus.tooManyRequests;
    }
    expect(limited, isTrue);
  });

  test('songs play through the box, pieces signed', () async {
    final token = await signIn('Main', server.passwordFor('main'));
    final music = ServerMusicCatalog(base: base(), token: token);
    final audio = (await music.audio('abcdefghijk'))!;
    expect(audio.gainDb, -3.5);
    expect(audio.duration, const Duration(seconds: 215));
    expect(audio.playlist.queryParameters['api_key'], token);
    expect(audio.playlist.path, '/Audio/abcdefghijk/main.m3u8');

    final playlist = await http.get(audio.playlist);
    expect(playlist.statusCode, 200);
    final lines = playlist.body
        .split('\n')
        .where((l) => l.isNotEmpty && !l.startsWith('#'))
        .toList();
    expect(lines, hasLength(2));
    expect(lines.every((l) => l.startsWith('/Audio/abcdefghijk/seg?')), isTrue);
    // Both pieces (relative and absolute) come through the box.
    final first = await http.get(Uri.parse('${base()}${lines[0]}'));
    expect(first.body, 'piece /hls/abcdefghijk/seg-0.ts');
    final second = await http.get(Uri.parse('${base()}${lines[1]}'));
    expect(second.body, 'piece /abs/seg-1.ts');
    expect(upstreamHits, contains('/abs/seg-1.ts'));

    // The box fetches only the pieces it handed out.
    final forged = Uri.parse('${base()}${lines[0]}');
    final tampered = forged.replace(queryParameters: {
      ...forged.queryParameters,
      'u': base64Url.encode(utf8.encode('http://example.com/secret')),
    });
    expect((await http.get(tampered)).statusCode, 403);
    // A piece whose link ran out: the song's address is asked for again.
    segmentStatus = 403;
    expect((await http.get(Uri.parse('${base()}${lines[0]}'))).statusCode, 410);
    expect(forgotten, ['abcdefghijk']);
  });

  test('off: nothing answers', () async {
    final port = server.port;
    await server.setOn(false);
    await expectLater(
        http.get(Uri.parse('http://127.0.0.1:$port/System/Info/Public')),
        throwsA(anything));
    expect(server.running, isFalse);
  });

  test('the switch, passwords and devices stay on this device', () async {
    server.passwordFor('main');
    final saved = storage.getMusicServer();
    expect(saved['on'], isTrue);
    expect((saved['pw'] as Map).keys, ['main']);
    expect(storage.exportForTransfer().keys,
        isNot(contains('vesper_music_server')));
  });
}
