// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nox_iptv/services/music/music_models.dart';
import 'package:nox_iptv/services/music/music_taste.dart';
import 'package:nox_iptv/services/music/ytm_client.dart';

/// YouTube Music's big answers are read on an isolate (Personalize stalled
/// while typing, 2026-12-13), with the same result as in place.
void main() {
  YtmClient client(String fixture, {bool kids = false, int status = 200}) =>
      YtmClient(
        client: MockClient((_) async => http.Response.bytes(
            fixture.startsWith('{') || fixture.startsWith('<')
                ? utf8.encode(fixture)
                : File('test/fixtures/music/$fixture.json').readAsBytesSync(),
            status)),
        country: () => 'US',
        language: () => 'en',
        signIn: () => null,
        renewed: (_, __) {},
        expired: (_) {},
        kids: () => kids,
      );

  late int usual;
  setUp(() {
    usual = YtmClient.isolateBytes;
    YtmClient.debugIsolateReads = 0;
  });
  tearDown(() => YtmClient.isolateBytes = usual);

  /// The same call read in place and on an isolate.
  Future<(T, T)> both<T>(String fixture, Future<T> Function(YtmClient c) ask,
      {bool kids = false}) async {
    YtmClient.isolateBytes = 1 << 30;
    YtmClient.debugIsolateReads = 0;
    final here = await ask(client(fixture, kids: kids));
    expect(YtmClient.debugIsolateReads, 0);
    YtmClient.isolateBytes = 0;
    final aside = await ask(client(fixture, kids: kids));
    expect(YtmClient.debugIsolateReads, greaterThan(0),
        reason: 'the parser must be sendable to an isolate');
    YtmClient.debugIsolateReads = 0;
    return (here, aside);
  }

  List<String> ids(Iterable<Object> items) => [
        for (final i in items)
          if (i is MusicTrack) i.videoId else if (i is MusicCollection) i.id
      ];
  List<String> ofShelves(List<MusicShelf> s) => [
        for (final x in s) ...[x.title, ...ids(x.items)]
      ];

  for (final kids in [false, true]) {
    test('every kind of answer, kids $kids', () async {
      void same((List<Object?>, List<Object?>) r) {
        expect(r.$1, isNotEmpty);
        expect(r.$2, r.$1);
      }

      same(await both(
          'mood_genre_rock',
          (c) async =>
              [for (final a in genreArtists(await c.page('x'))) a.title],
          kids: kids));
      same(await both(
          'charts_country_fr', (c) async => ofShelves(await c.charts()),
          kids: kids));
      same(await both('FEmusic_home', (c) async => ofShelves(await c.home()),
          kids: kids));
      same(await both(
          'FEmusic_moods_and_genres', (c) async => ids(await c.moods()),
          kids: kids));
      same(await both(
          'search_songs', (c) async => ids(await c.searchSongs('x')),
          kids: kids));
      same(await both(
          'search_all', (c) async => ids((await c.search('x')).artists),
          kids: kids));
      same(await both(
          'suggestions', (c) async => (await c.suggestions('x')).words,
          kids: kids));
      same(await both(
          'next_radio', (c) async => ids((await c.radio('x')).tracks),
          kids: kids));
      // A long playlist's next songs, with the page they belong to.
      final album = await client('album').page('x');
      await both(
          'album', (c) async => ids((await c.more('t', page: album)).tracks));
    });
  }

  test('the usual limit: a genre page aside, a small answer in place',
      () async {
    YtmClient.isolateBytes = 64 * 1024;
    await client('FEmusic_moods_and_genres').moods();
    expect(YtmClient.debugIsolateReads, 0);
    await client('mood_genre_rock').page('x');
    expect(YtmClient.debugIsolateReads, 1);
  });

  for (final bytes in [0, 1 << 30]) {
    test('not JSON is "no answer" too (isolate from $bytes)', () async {
      YtmClient.isolateBytes = bytes;
      await expectLater(
          client('<html>').home(), throwsA(isA<MusicUnavailable>()));
    });
  }

  test('what it costs (PC)', () async {
    final raw = File('test/fixtures/music/mood_genre_rock.json');
    YtmClient.isolateBytes = 1 << 30;
    final w = Stopwatch()..start();
    for (var i = 0; i < 10; i++) {
      await client('mood_genre_rock').page('x');
    }
    final here = w.elapsedMilliseconds / 10;
    YtmClient.isolateBytes = 0;
    w.reset();
    for (var i = 0; i < 10; i++) {
      await client('mood_genre_rock').page('x');
    }
    // ignore: avoid_print
    print('COST ${raw.lengthSync()} bytes: in place $here ms, '
        'isolate ${w.elapsedMilliseconds / 10} ms');
  });
}
