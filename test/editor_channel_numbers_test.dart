import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/playlist_profile.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/channel_numbers.dart';
import 'package:nox_iptv/services/playback_service.dart';
import 'package:nox_iptv/services/playlist_editor_server.dart';
import 'package:nox_iptv/services/playlist_edits.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/playlist_session.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The playlist editor's own channel numbers (di5cord20, Discord 2026-12-11:
/// "In addition to inheriting provider channels, provide the ability to
/// override or create custom channel numbers"): stored in the editor layer,
/// shown and typed instead of the provider's, and set across playlists from
/// Channel order's Number from….
class RealHttp extends HttpOverrides {}

class TwoPlaylists extends PlaylistManager {
  TwoPlaylists(StorageService storage, this.sessions)
      : super(storage, CatalogDatabase());
  final List<PlaylistSession> sessions;
  @override
  List<PlaylistProfile> get profiles => [for (final s in sessions) s.profile];
  @override
  PlaylistSession? editorSession(String id) {
    for (final s in sessions) {
      if (s.profile.id == id) return s;
    }
    return null;
  }
}

Channel live(String playlist, String raw, String name, {int? number}) =>
    Channel(
        id: '$playlist::$raw',
        rawId: raw,
        playlistId: playlist,
        name: name,
        group: 'Sports',
        url: 'https://example.com/$raw',
        number: number);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Channel numbers in the editor layer', () {
    test('the editor number wins; the provider number is kept underneath',
        () {
      final c = live('p', 'a', 'TSN 1', number: 501);
      expect(c.number, 501);
      final edits = PlaylistEdits(numbers: {'a': 7});
      edits.apply([c]);
      expect(c.number, 7);
      expect(c.sourceNumber, 501);
      // A copy (another source's stream) keeps both; the saved channel
      // keeps only the provider's.
      final copy = c.copyWith(url: 'https://example.com/other');
      expect(copy.number, 7);
      expect(copy.sourceNumber, 501);
      expect(c.toJson()['number'], 501);
      // Back to the provider's once the layer has none for it.
      PlaylistEdits().apply([c]);
      expect(c.number, 501);
    });

    test('a channel with no provider number gets one from the editor', () {
      final c = live('p', 'b', 'CBC');
      expect(c.number, isNull);
      PlaylistEdits(numbers: {'b': 2}).apply([c]);
      expect(c.number, 2);
    });

    test('saved and read back; anything but 1-999999 is left out', () {
      final e = PlaylistEdits.decode(jsonEncode({
        'numbers': {
          'a': 7,
          'b': '12',
          'c': 0,
          'd': 1000000,
          'e': 'abc',
          'f': 2.5,
          'g': 3.0,
        },
      }));
      expect(e.numbers, {'a': 7, 'b': 12, 'g': 3});
      expect(e.isEmpty, isFalse);
      final again = PlaylistEdits.decode(e.encode());
      expect(again.numbers, {'a': 7, 'b': 12, 'g': 3});
      // A layer saved before numbers existed reads as none.
      expect(PlaylistEdits.decode('{"names":{"a":"X"}}').numbers, isEmpty);
      expect(PlaylistEdits().toJson().containsKey('numbers'), isFalse);
    });

    test('the remote finds a channel by its editor number', () {
      final a = live('p', 'a', 'TSN 1', number: 501);
      final b = live('p', 'b', 'TSN 2', number: 502);
      final list = [a, b];
      expect(ChannelNumbers.find(501, shown: list, all: () => list), same(a));
      PlaylistEdits(numbers: {'b': 1}).apply(list);
      ChannelNumbers.forget();
      expect(ChannelNumbers.find(1, shown: list, all: () => list), same(b));
      expect(ChannelNumbers.find(502, shown: list, all: () => list), isNull);
      expect(
          ChannelNumbers.shown(list, 1, provider: true, positions: false), 1);
    });

    test('a list scanned before the editor numbered it is scanned again', () {
      final a = live('p', 'a', 'CBC');
      final list = [a];
      expect(ChannelNumbers.anyNumbered(list), isFalse);
      PlaylistEdits(numbers: {'a': 4}).apply(list);
      ChannelNumbers.forget();
      expect(ChannelNumbers.anyNumbered(list), isTrue);
      expect(ChannelNumbers.widestDigits(list, provider: true), 1);
    });
  });

  group('Editor server', () {
    late StorageService storage;
    late PlaylistSession one, two;
    late TwoPlaylists manager;
    late PlaybackService playback;
    late PlaylistEditorServer server;
    late HttpClient client;
    late Uri base;

    PlaylistSession session(String id, List<Channel> channels) =>
        PlaylistSession(
            profile: PlaylistProfile(
                id: id,
                name: id == 'p' ? 'Main' : 'Other',
                mode: 'm3u',
                m3uUrl: 'https://example.com/$id.m3u',
                sortOrder: 0,
                createdAt: DateTime(2026)),
            storage: storage,
            catalogDb: CatalogDatabase(),
            favoriteIds: () => {},
            favoriteSeriesIds: () => {},
            isRestrictedViewer: () => false,
            onNotify: () {})
          ..channels = channels;

    setUp(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler(
              'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
              (_) async => const StandardMessageCodec().encodeMessage([null]));
      SharedPreferences.setMockInitialValues({});
      storage = StorageService();
      await storage.init();
      one = session('p', [
        live('p', 'a', 'TSN 1', number: 501),
        live('p', 'b', 'TSN 2', number: 502),
      ]);
      two = session('q', [live('q', 'x', 'ESPN')]);
      manager = TwoPlaylists(storage, [one, two]);
      playback = PlaybackService(storage, manager);
      server = PlaylistEditorServer(manager, playback, storage);
      await server.start();
      base = Uri.parse(server.address!);
      client =
          HttpOverrides.runWithHttpOverrides(() => HttpClient(), RealHttp());
    });

    tearDown(() async {
      client.close(force: true);
      await server.stop();
      server.dispose();
      playback.dispose();
      manager.dispose();
    });

    Future<({int status, Map data})> request(String path,
        {Object? body}) async {
      final req = await client.openUrl(
          body == null ? 'GET' : 'POST', base.resolve(path));
      req.headers.set('x-editor-code', server.code);
      req.headers.set('x-editor-viewer', 'main');
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode(body));
      }
      final res = await req.close();
      final data = await utf8.decoder.bind(res).join();
      return (
        status: res.statusCode,
        data: data.isEmpty ? {} : jsonDecode(data) as Map
      );
    }

    test('channels list the provider numbers; Save keeps the editor numbers',
        () async {
      var r = await request('/api/channels?pl=p');
      expect(r.status, 200);
      final channels = (r.data['channels'] as List).cast<Map>();
      expect(channels.map((c) => c['no']), [501, 502]);

      r = await request('/api/edits?pl=p', body: {
        'edits': {
          'numbers': {'b': 3},
        },
      });
      expect(r.status, 200);
      expect(one.edits.numbers, {'b': 3});
      expect(one.channels[1].number, 3);
      expect(one.channels[1].sourceNumber, 502);
      final stored =
          PlaylistEdits.decode(storage.getPlaylistEditsJson('p')).numbers;
      expect(stored, {'b': 3});
      r = await request('/api/channels?pl=p');
      expect((r.data['edits'] as Map)['numbers'], {'b': 3});
    });

    test('Number from… sets numbers on every playlist it names, then clears',
        () async {
      one.edits = PlaylistEdits(names: {'a': 'TSN One'});
      var r = await request('/api/numbers', body: {
        'numbers': {'p::a': 10, 'q::x': 11, 'p::b': 12},
      });
      expect(r.status, 200);
      expect(r.data['changed'], 3);
      expect(one.edits.numbers, {'a': 10, 'b': 12});
      expect(one.edits.names, {'a': 'TSN One'}, reason: 'the rest kept');
      expect(two.edits.numbers, {'x': 11});
      expect(two.channels.single.number, 11);
      expect(
          PlaylistEdits.decode(storage.getPlaylistEditsJson('q')).numbers,
          {'x': 11});

      // The same again changes nothing.
      r = await request('/api/numbers', body: {
        'numbers': {'p::a': 10},
      });
      expect(r.data['changed'], 0);

      // null = back to the provider's.
      r = await request('/api/numbers', body: {
        'numbers': {'p::a': null, 'q::x': null},
      });
      expect(r.data['changed'], 2);
      expect(one.edits.numbers, {'b': 12});
      expect(one.channels.first.number, 501);
      expect(two.edits.numbers, isEmpty);
    });

    test('Number from… refuses a bad number and a bad id', () async {
      var r = await request('/api/numbers', body: {
        'numbers': {'p::a': 0},
      });
      expect(r.data['error'], contains('whole numbers'));
      expect(one.edits.numbers, isEmpty);
      r = await request('/api/numbers', body: {
        'numbers': {'no-playlist': 4},
      });
      expect(r.status, isNot(200));
      expect(one.edits.numbers, isEmpty);
    });
  });
}
