// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nox_iptv/screens/music/music_personalize_screen.dart';
import 'package:nox_iptv/screens/music/music_tabs.dart';
import 'package:nox_iptv/services/music/music_catalog.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/music/music_home.dart';
import 'package:nox_iptv/services/music/music_library.dart';
import 'package:nox_iptv/services/music/music_models.dart';
import 'package:nox_iptv/services/music/music_taste.dart';
import 'package:nox_iptv/services/music/ytm_account.dart';
import 'package:nox_iptv/services/music/ytm_client.dart';
import 'package:nox_iptv/services/music/ytm_parser.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A catalog whose picks' pages (artist / genre pages, a country's charts)
/// wait for [release], counting how many are asked at once.
class _Slow implements MusicCatalog {
  _Slow(this._inner, {required this.onStart, required this.onEnd});

  final YtmClient _inner;
  final void Function() onStart;
  final void Function() onEnd;
  final _gate = Completer<void>();
  int pagesDone = 0;

  void release() => _gate.complete();

  Future<T> _held<T>(Future<T> Function() ask) async {
    onStart();
    try {
      await _gate.future;
      return await ask();
    } finally {
      onEnd();
      pagesDone++;
    }
  }

  @override
  Future<MusicPage> page(String id, {String? params}) =>
      _held(() => _inner.page(id, params: params));

  @override
  Future<List<MusicShelf>> charts({String? country}) => country == null
      ? _inner.charts()
      : _held(() => _inner.charts(country: country));

  // What Home asks besides the picks: answered at once.
  @override
  bool get signedIn => false;
  @override
  Future<List<MusicShelf>> home() => _inner.home();
  @override
  Future<List<MusicCollection>> moods() => _inner.moods();
  @override
  Future<MusicRadio> radio(String videoId,
          {String? playlistId, String? params}) =>
      _inner.radio(videoId, playlistId: playlistId, params: params);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

/// V-Musik settings > Personalize (owner, 2026-12-12): the picks, Home's
/// rows from them, history taking over, kids, and the page with a remote.
/// Every answer is a real one saved from YouTube Music signed out
/// (test/fixtures/music, 2026-12-12): no live calls.
void main() {
  Object? fixture(String name) =>
      jsonDecode(File('test/fixtures/music/$name.json').readAsStringSync());

  /// A YtmClient answering from the fixtures; [asked] gets each request's
  /// endpoint and body.
  YtmClient fakeYtm(List<(String, Map)> asked,
      {bool kids = false, YtmSignIn? Function()? signIn}) {
    String pick(String endpoint, Map body) {
      if (endpoint.endsWith('/next')) return 'next_radio';
      if (endpoint.endsWith('/search')) return 'search_artists';
      final id = '${body['browseId']}';
      if (id == 'FEmusic_moods_and_genres') return 'FEmusic_moods_and_genres';
      if (id == 'FEmusic_moods_and_genres_category') return 'mood_genre_rock';
      if (id == 'FEmusic_charts') {
        return body['formData'] == null
            ? 'FEmusic_charts'
            : 'charts_country_fr';
      }
      if (id == 'FEmusic_home') return 'FEmusic_home';
      if (id.startsWith('UC')) return 'artist';
      return 'playlist';
    }

    return YtmClient(
      client: MockClient((request) async {
        final body = jsonDecode(request.body) as Map;
        asked.add((request.url.path, body));
        final file =
            File('test/fixtures/music/${pick(request.url.path, body)}.json');
        return http.Response.bytes(file.readAsBytesSync(), 200);
      }),
      country: () => 'US',
      signIn: signIn ?? () => null,
      renewed: (_, __) {},
      expired: (_) {},
      kids: () => kids,
    );
  }

  const rock = MusicCollection(
      id: 'FEmusic_moods_and_genres_category',
      kind: MusicCollectionKind.mood,
      title: 'Rock',
      params: 'ggMPOg1uXzJKTm5jUEZ5Uzlu');
  const daftPunk = MusicCollection(
      id: 'UCRr1xG_2WIDs18a6cIiCxeA',
      kind: MusicCollectionKind.artist,
      title: 'Daft Punk');
  const picks =
      MusicTaste(genres: [rock], artists: [daftPunk], countries: ['FR']);

  group('what the service answers (saved answers)', () {
    test('a genre page: its songs\' artists, its playlists', () {
      final page = parsePage(
          fixture('mood_genre_rock'), 'FEmusic_moods_and_genres_category');
      final artists = genreArtists(page);
      expect(artists, isNotEmpty);
      expect(artists.every((a) => a.id.startsWith('UC')), isTrue);
      expect(artists.map((a) => a.title), contains('Journey'));
      final home = tasteHomeOf(
          artists: const [],
          artistPages: const [],
          genres: const [rock],
          genrePages: [page],
          countries: const [],
          charts: const []);
      expect(home.shelves.single.title, 'Rock');
      expect(
          home.shelves.single.items.whereType<MusicCollection>(),
          everyElement(predicate<MusicCollection>(
              (c) => c.kind == MusicCollectionKind.playlist)));
      expect(home.songs, isNotEmpty);
      expect(home.songs.where((t) => t.isVideo), isEmpty);
    });

    test('a country\'s charts: top artists and chart playlists', () {
      final shelves = parseShelves(fixture('charts_country_fr'));
      expect(chartArtists(shelves).first.title, 'Jul');
      // 40 in the real answer; the saved copy keeps 12 of each shelf.
      expect(chartArtists(shelves), hasLength(12));
      expect(chartPlaylists(shelves).map((p) => p.title),
          contains('Top 100 Music Videos France'));
    });

    test('an artist page: related artists and a Mix', () {
      final page = parsePage(fixture('artist'), 'UCRr1xG_2WIDs18a6cIiCxeA');
      expect(relatedArtists(page), isNotEmpty);
      expect(page.radio?.playlistId, startsWith('RD'));
      expect(page.tracks, isNotEmpty);
    });

    test('genres: every button, with the params a page needs', () async {
      final genres = await MusicTasteSuggest(catalog: fakeYtm([])).genres();
      final rockButton = genres.firstWhere((g) => g.title == 'Rock');
      expect(rockButton.params, isNotNull);
    });

    test('artists from the picked genre and country, taken in turns', () async {
      final asked = <(String, Map)>[];
      final artists = await MusicTasteSuggest(catalog: fakeYtm(asked))
          .artistsFor(const MusicTaste(genres: [rock], countries: ['FR']));
      // The country's charts were asked for FR.
      expect(
          asked.any((a) =>
              a.$2['browseId'] == 'FEmusic_charts' &&
              (a.$2['formData'] as Map)['selectedValues'][0] == 'FR'),
          isTrue);
      expect(artists.take(2).map((a) => a.title), contains('Jul'));
      expect(artists.map((a) => a.title), contains('Journey'));
      expect(artists.map((a) => a.id).toSet(), hasLength(artists.length));
    });

    test('search finds artists by name', () async {
      final found =
          await MusicTasteSuggest(catalog: fakeYtm([])).search('daft punk');
      expect(found.first.title, 'Daft Punk');
      expect(found.every((a) => a.kind == MusicCollectionKind.artist), isTrue);
    });

    test('charts: only a two-letter code is sent', () async {
      final asked = <(String, Map)>[];
      final ytm = fakeYtm(asked);
      await ytm.charts(country: 'fr1');
      await ytm.charts();
      expect(asked.where((a) => a.$2['formData'] != null), isEmpty);
      await ytm.charts(country: 'BR');
      expect(asked.last.$2['formData'], {
        'selectedValues': ['BR']
      });
    });
  });

  group('saved per profile, with the library', () {
    late StorageService storage;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      storage = StorageService();
      await storage.init();
    });

    test('each profile has its own picks', () async {
      final library = MusicLibrary(storage);
      await library.setTaste(picks);
      expect(library.taste.signature, picks.signature);
      expect(library.taste.at, isNotNull);

      await storage.setActiveViewerId('kid');
      expect(library.taste.isEmpty, isTrue);
      await library.setTaste(const MusicTaste(countries: ['JP']));

      await storage.setActiveViewerId('main');
      expect(library.taste.artists.single.title, 'Daft Punk');
      expect(library.taste.genres.single.params, rock.params);
      expect(library.taste.countries, ['FR']);
    });

    test('saved in the library\'s own key, beside its songs', () async {
      final library = MusicLibrary(storage);
      await library.setLiked(
          const MusicTrack(videoId: 'v1', title: 'One', artists: []), true);
      await library.setTaste(picks);
      final saved = jsonDecode(storage.getMusicLibrary()!) as Map;
      expect(saved['liked'], ['v1']);
      expect((saved['taste'] as Map)['c'], ['FR']);
      // Read again from storage (a sync wrote it): same picks.
      expect(MusicLibrary(storage).taste.signature, picks.signature);
    });

    test('Not now, Reset', () async {
      final library = MusicLibrary(storage);
      await library.dismissTastePrompt();
      expect(library.taste.dismissed, isTrue);
      await library.setTaste(picks);
      expect(library.taste.dismissed, isTrue, reason: 'stays put away');
      await library.resetTaste();
      expect(library.taste.isEmpty, isTrue);
      expect(library.taste.dismissed, isFalse);
      expect(jsonDecode(storage.getMusicLibrary()!), isNot(contains('taste')));
    });

    test('a library from an older build has no picks', () async {
      await storage.setMusicLibrary('{"liked":[],"playlists":[],"saved":[],'
          '"songs":[]}');
      expect(MusicLibrary(storage).taste.isEmpty, isTrue);
      // Codes no chart has are left out.
      final t = MusicTaste.fromJson({
        'c': ['FR', 'XX', 'US'],
        'g': [
          {'id': 'x'}
        ]
      });
      expect(t.countries, ['FR', 'US']);
      expect(t.genres.single.kind, MusicCollectionKind.mood);
    });
  });

  group('Home', () {
    MusicPlay play(String id, Duration ago, DateTime now) => (
          track: MusicTrack(videoId: id, title: id, artists: const []),
          at: now.subtract(ago)
        );

    test('a new profile with picks: rows and Quick picks from them', () async {
      final data = await MusicHome(
        ytm: fakeYtm([]),
        library: () => null,
        account: () => null,
        taste: () => picks,
      ).load(waitForPicks: true);
      expect(data.tastePrompt, isFalse);
      expect(data.picksFromTaste, isTrue);
      expect(data.quickPicks, isNotEmpty);
      expect(data.quickPicks.length, lessThanOrEqualTo(20));
      expect(data.tasteStations.single.artist.name, 'Daft Punk');
      expect(data.tasteShelves.map((s) => s.title), ['Rock', 'Top in France']);
      expect(data.organic, isTrue);
    });

    test('Home never waits for the picks: they come after, 4 pages at a time',
        () async {
      var inFlight = 0, most = 0;
      final asked = <(String, Map)>[];
      final ytm = fakeYtm(asked);
      final slow = _Slow(ytm,
          onStart: () {
            inFlight++;
            if (inFlight > most) most = inFlight;
          },
          onEnd: () => inFlight--);
      final many = MusicTaste(
        genres: const [rock, rock, rock, rock],
        artists: [
          for (var i = 0; i < 8; i++)
            MusicCollection(
                id: 'UCartist$i',
                kind: MusicCollectionKind.artist,
                title: 'Artist $i')
        ],
        countries: const ['FR', 'US', 'BR'],
      );
      final home = MusicHome(
          ytm: slow,
          library: () => null,
          account: () => null,
          taste: () => many);
      final first = await home.load();
      // Home came before any of the picks' pages answered.
      expect(first.tasteShelves, isEmpty);
      expect(first.tasteStations, isEmpty);
      expect(first.morePicks, isNotNull);
      expect(slow.pagesDone, 0);
      slow.release();
      final full = await first.morePicks!;
      expect(full, isNotNull);
      expect(full!.tasteStations, hasLength(8));
      expect(full.tasteShelves.map((s) => s.title),
          containsAll(['Top in France', 'Top in Brazil']));
      expect(full.picksFromTaste, isTrue);
      expect(most, lessThanOrEqualTo(MusicHome.maxAsked));
      expect(slow.pagesDone, 15);

      // Kept 6 hours: the next Home has them at once, nothing asked again.
      final again = await home.load();
      expect(again.morePicks, isNull);
      expect(again.tasteStations, hasLength(8));
      expect(slow.pagesDone, 15);
    });

    test('a new profile without picks: the offer, until Not now', () async {
      final home =
          MusicHome(ytm: fakeYtm([]), library: () => null, account: () => null);
      expect((await home.load(waitForPicks: true)).tastePrompt, isTrue);
      final dismissed = await MusicHome(
              ytm: fakeYtm([]),
              library: () => null,
              account: () => null,
              taste: () => const MusicTaste(dismissed: true))
          .load(waitForPicks: true);
      expect(dismissed.tastePrompt, isFalse);
    });

    test('history takes over as it grows', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = StorageService();
      await storage.init();
      final library = MusicLibrary(storage);
      final now = DateTime.now();
      // Thin: 2 songs played. History first, then the picks' songs.
      await library.importPlays([
        play('a', const Duration(hours: 5), now),
        play('b', const Duration(hours: 6), now),
      ]);
      final thin = await MusicHome(
          ytm: fakeYtm([]),
          library: () => library,
          account: () => null,
          taste: () => picks).load(waitForPicks: true);
      expect(thin.picksFromTaste, isFalse);
      expect(thin.tasteShelves, hasLength(2));
      final historyOnly = await MusicHome(
          ytm: fakeYtm([]),
          library: () => library,
          account: () => null,
          taste: () => MusicTaste.empty).load(waitForPicks: true);
      expect(thin.quickPicks.take(historyOnly.quickPicks.length),
          historyOnly.quickPicks);
      expect(thin.quickPicks.length, 20);

      // Rich: 20 different songs. Quick picks are history's alone; the
      // picks keep a couple of rows.
      await library.importPlays([
        for (var i = 0; i < 20; i++)
          play('s$i', Duration(days: 3, hours: i), now)
      ]);
      final rich = await MusicHome(
          ytm: fakeYtm([]),
          library: () => library,
          account: () => null,
          taste: () => picks).load(waitForPicks: true);
      final richHistory = await MusicHome(
          ytm: fakeYtm([]),
          library: () => library,
          account: () => null,
          taste: () => MusicTaste.empty).load(waitForPicks: true);
      expect(rich.tasteShelves, hasLength(1));
      expect(rich.tasteStations, isNotEmpty);
      expect(rich.picksFromTaste, isFalse);
      expect(rich.quickPicks.length, richHistory.quickPicks.length);
    });

    test('signed in: the account\'s Home, the picks add two rows at most',
        () async {
      final signIn = YtmSignIn(
          cookies: const {'SAPISID': 'x', '__Secure-3PAPISID': 'x'},
          linked: DateTime(2026));
      final data = await MusicHome(
        ytm: fakeYtm([], signIn: () => signIn),
        library: () => null,
        account: () => signIn,
        taste: () => picks,
      ).load(waitForPicks: true);
      expect(data.signedIn, isTrue);
      expect(data.youtube, isNotEmpty);
      expect(data.tasteStations.length + data.tasteShelves.length,
          lessThanOrEqualTo(2));
      expect(data.tastePrompt, isFalse);
    });

    test('a kids profile: safety mode on every request, no music video',
        () async {
      final asked = <(String, Map)>[];
      final data = await MusicHome(
        ytm: fakeYtm(asked, kids: true),
        library: () => null,
        account: () => null,
        taste: () => picks,
      ).load(waitForPicks: true);
      expect(asked, isNotEmpty);
      for (final (_, body) in asked) {
        expect((body['context'] as Map)['user'], {'enableSafetyMode': true});
      }
      expect(data.quickPicks.where((t) => t.isVideo), isEmpty);
      for (final s in data.tasteShelves) {
        expect(
            s.items.whereType<MusicTrack>().where((t) => t.isVideo), isEmpty);
      }
    });
  });

  group("Home's offer", () {
    testWidgets('a new listener: Make V-Musik yours, until Not now',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = StorageService();
      await storage.init();
      final library = MusicLibrary.instance = MusicLibrary(storage);
      final prefs = AppPreferences(storage);
      await prefs.init();
      MusicCatalog.debugOverride = fakeYtm([]);
      MusicHome.instance.debugReset();
      addTearDown(() {
        MusicLibrary.instance = null;
        MusicCatalog.debugOverride = null;
        MusicHome.instance.debugReset();
      });
      tester.view.physicalSize = const Size(960, 540);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ChangeNotifierProvider.value(
        value: prefs,
        child: const MaterialApp(home: Scaffold(body: MusicHomeTab(tv: true))),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Make V-Musik yours'), findsOneWidget);
      expect(find.text('Personalize'), findsOneWidget);

      // Picks made elsewhere (Personalize): Home shows their rows.
      await library.setTaste(picks);
      await tester.pumpAndSettle();
      expect(find.text('Make V-Musik yours'), findsNothing);
      expect(find.text('Your artists'), findsOneWidget);
      expect(find.text('Quick picks'), findsOneWidget);

      // Reset: offered again; Not now puts it away for good.
      await library.resetTaste();
      await tester.pumpAndSettle();
      expect(find.text('Make V-Musik yours'), findsOneWidget);
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      expect(find.text('Make V-Musik yours'), findsNothing);
      expect(library.taste.dismissed, isTrue);
    });
  });

  group('the page', () {
    late StorageService storage;
    late AppPreferences prefs;
    late MusicLibrary library;

    Future<void> pumpPage(WidgetTester tester,
        {required Size size, bool tv = true, EdgeInsets? margins}) async {
      SharedPreferences.setMockInitialValues({});
      storage = StorageService();
      await storage.init();
      library = MusicLibrary(storage);
      prefs = AppPreferences(storage);
      await prefs.init();
      prefs.isTelevision = tv;
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      if (margins != null) {
        tester.view.padding = FakeViewPadding(
            left: margins.left,
            top: margins.top,
            right: margins.right,
            bottom: margins.bottom);
      }
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ChangeNotifierProvider.value(
        value: prefs,
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => MusicPersonalizeScreen(
                              suggest: MusicTasteSuggest(catalog: fakeYtm([])),
                              library: library))),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    Future<void> key(WidgetTester tester, LogicalKeyboardKey k) async {
      await tester.sendKeyEvent(k);
      await tester.pumpAndSettle();
    }

    FocusNode? focused() => FocusManager.instance.primaryFocus;

    bool focusedIn(WidgetTester tester, Finder f) {
      final node = focused();
      if (node?.context == null) return false;
      return find
          .descendant(of: f, matching: find.byWidget(node!.context!.widget))
          .evaluate()
          .isNotEmpty;
    }

    testWidgets('TV remote: genres, countries, artists, saved', (tester) async {
      await pumpPage(tester, size: const Size(960, 540));
      expect(tester.takeException(), isNull);
      expect(find.text('Rock'), findsOneWidget);
      // The first genre has the remote; Right = the next one.
      expect(
          focusedIn(tester, find.byKey(const ValueKey('personalize-genre-0'))),
          isTrue);
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(
          focusedIn(tester, find.byKey(const ValueKey('personalize-genre-1'))),
          isTrue);
      // Down = the same column, one row down.
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focused()?.hasFocus, isTrue);
      expect(
          focusedIn(tester, find.byKey(const ValueKey('personalize-genre-1'))),
          isFalse);
      // Pick Rock.
      await tester.ensureVisible(find.text('Rock'));
      await tester.tap(find.text('Rock'));
      await tester.pumpAndSettle();
      expect(find.text('1 picked'), findsOneWidget);

      // Hold Down 2 s: the buttons (Next).
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump(const Duration(seconds: 2, milliseconds: 100));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(focusedIn(tester, find.byKey(const ValueKey('personalize-next'))),
          isTrue);
      await key(tester, LogicalKeyboardKey.enter);
      expect(find.text('Countries'), findsOneWidget);
      await tester.ensureVisible(find.textContaining('France'));
      await tester.tap(find.textContaining('France'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('personalize-next')));
      await tester.pumpAndSettle();
      expect(find.text('Artists'), findsOneWidget);
      expect(find.text('Jul'), findsOneWidget);
      expect(find.text('Journey'), findsOneWidget);
      await tester.tap(find.text('Jul'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const ValueKey('personalize-next')));
      await tester.pumpAndSettle();
      expect(find.byType(MusicPersonalizeScreen), findsNothing);
      expect(library.taste.genres.single.title, 'Rock');
      expect(library.taste.countries, ['FR']);
      expect(library.taste.artists.first.title, 'Jul');
    });

    // Evilmaggot, 2026-12-13 (onn 4K Pro): the artist search showed nothing
    // with the remote on it.
    for (final tv in [true, false]) {
      testWidgets(
          tv
              ? 'TV: a ring on the artist search while the remote is on it'
              : 'phone: no ring on the artist search', (tester) async {
        await pumpPage(tester, size: const Size(960, 540), tv: tv);
        for (var i = 0; i < 2; i++) {
          await tester.tap(find.byKey(const ValueKey('personalize-next')));
          await tester.pumpAndSettle();
        }
        final field = find.byKey(const ValueKey('personalize-search'));
        // The border Flutter draws for the field's state now.
        BorderSide drawn() {
          final d = tester.widget<InputDecorator>(find.descendant(
              of: field, matching: find.byType(InputDecorator)));
          return ((d.isFocused ? d.decoration.focusedBorder : null) ??
                  d.decoration.border!)
              .borderSide;
        }

        final node = tester.widget<TextField>(field).focusNode!;
        node.requestFocus();
        await tester.pumpAndSettle();
        expect(node.hasFocus, isTrue);
        expect(tester.widget<TextField>(field).readOnly, tv);
        if (tv) {
          expect(drawn().width, 2);
          expect(drawn().color,
              Theme.of(tester.element(field)).colorScheme.primary);
        } else {
          expect(drawn(), BorderSide.none);
        }
        node.unfocus();
        await tester.pumpAndSettle();
        expect(drawn(), BorderSide.none);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('typing redraws the search field, not the artists',
        (tester) async {
      await pumpPage(tester, size: const Size(960, 540), tv: false);
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.byKey(const ValueKey('personalize-next')));
        await tester.pumpAndSettle();
      }
      final tile = find
          .byWidgetPredicate((w) =>
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>)
                  .value
                  .startsWith('personalize-artist-'))
          .first;
      final before = tester.widget(tile);
      expect(find.byIcon(Icons.close), findsNothing);
      await tester.enterText(
          find.byKey(const ValueKey('personalize-search')), 'daft');
      await tester.pump();
      // The X came with the text; the tile is the very same widget.
      expect(find.byTooltip('Clear'), findsOneWidget);
      expect(identical(tester.widget(tile), before), isTrue);
      await tester.tap(find.byTooltip('Clear'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Clear'), findsNothing);
    });

    testWidgets('Up from Next goes back to the tiles', (tester) async {
      await pumpPage(tester, size: const Size(960, 540));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump(const Duration(seconds: 2, milliseconds: 100));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(focusedIn(tester, find.byKey(const ValueKey('personalize-next'))),
          isTrue);
      await key(tester, LogicalKeyboardKey.arrowLeft);
      expect(focusedIn(tester, find.byKey(const ValueKey('personalize-back'))),
          isTrue);
      // Up: back to the tile the remote was on (the hold's first press
      // moved it one row down: genre 4 of a 4-column grid).
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(
          focusedIn(tester, find.byKey(const ValueKey('personalize-genre-4'))),
          isTrue);
      // Hold Up 2 s: the top (the first tile).
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump(const Duration(seconds: 2, milliseconds: 100));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(
          focusedIn(tester, find.byKey(const ValueKey('personalize-genre-0'))),
          isTrue);
    });

    testWidgets('Back saves what was picked', (tester) async {
      await pumpPage(tester, size: const Size(960, 540));
      await tester.ensureVisible(find.text('Jazz'));
      await tester.tap(find.text('Jazz'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(library.taste.genres.single.title, 'Jazz');
    });

    for (final (name, size, tv, margins) in [
      ('phone', const Size(360, 640), false, null),
      ('phone on its side', const Size(640, 360), false, null),
      ('TV', const Size(960, 540), true, null),
      (
        'Apple TV margins',
        const Size(960, 540),
        true,
        const EdgeInsets.symmetric(horizontal: 40, vertical: 30)
      ),
    ]) {
      testWidgets('fits a $name', (tester) async {
        await pumpPage(tester, size: size, tv: tv, margins: margins);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const ValueKey('personalize-next')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const ValueKey('personalize-next')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
            find.byKey(const ValueKey('personalize-search')), findsOneWidget);
        // The buttons stay on screen.
        final next =
            tester.getRect(find.byKey(const ValueKey('personalize-next')));
        expect(next.bottom, lessThanOrEqualTo(size.height));
        expect(next.right, lessThanOrEqualTo(size.width));
        // Never names the service.
        expect(find.textContaining('YouTube'), findsNothing);
      });
    }
  });
}
