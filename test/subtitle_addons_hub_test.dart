import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nox_iptv/models/archive_models.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/services/addon_service.dart';
import 'package:nox_iptv/services/archive_service.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/services/subtitle_tracks.dart';
import 'package:nox_iptv/utils/constants.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Subtitle add-ons (Settings > Add-ons) for Media Hub titles, asked with the
// title's IMDb id; and the preferred subtitle language falling back to them.

const _source = ArchiveSource(
  manifestUrl: 'https://aio.example/manifest.json',
  name: 'NoxAIO',
  catalogs: [
    ArchiveCatalog(type: ArchiveType.movie, id: 'tmdb.top', name: 'Popular'),
  ],
);

Future<StorageService> _storage({String? preferred}) async {
  SharedPreferences.setMockInitialValues({
    AppConstants.keyArchiveSources: jsonEncode([_source.toJson()]),
  });
  final storage = StorageService();
  await storage.init();
  await AddonService(storage).save(const [
    Addon(
        manifestUrl: AddonService.openSubtitlesManifest,
        name: 'OpenSubtitles v3',
        enabled: true),
  ]);
  if (preferred != null) await storage.setPreferredSubtitleLanguage(preferred);
  return storage;
}

/// OpenSubtitles answering for whatever id is asked; [asked] records paths.
MockClient _subtitles(List<String> asked) => MockClient((r) async {
      asked.add(r.url.path);
      return http.Response(
          jsonEncode({
            'subtitles': [
              {'url': 'https://subs.example/1.srt', 'lang': 'eng'},
              {'url': 'https://subs.example/2.srt', 'lang': 'fre'},
            ]
          }),
          200);
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Media Hub channels carry the IMDb id, also for tmdb: titles', () async {
    final service = ArchiveService(await _storage());
    const stream = ArchiveStream(url: 'https://cdn.example/v.mkv');
    final tmdbMovie = service.channelFor(
        _source,
        const ArchiveMeta(
            id: 'tmdb:557',
            type: ArchiveType.movie,
            name: 'Spider-Man',
            imdbId: 'tt0145487'),
        stream);
    expect(tmdbMovie.imdbId, 'tt0145487');
    expect(AddonService.supports(tmdbMovie), isTrue);

    final episode = service.channelFor(
        _source,
        const ArchiveMeta(
            id: 'tt0903747', type: ArchiveType.series, name: 'BB'),
        stream,
        episode: const ArchiveVideo(
            id: 'tt0903747:2:3',
            title: 'Bit by a Dead Bee',
            season: 2,
            episode: 3));
    expect(episode.imdbId, 'tt0903747');
    // Survives the history/resume round trip.
    expect(Channel.fromJson(episode.toJson()).imdbId, 'tt0903747');

    final noId = service.channelFor(
        _source,
        const ArchiveMeta(id: 'tmdb:1', type: ArchiveType.movie, name: 'X'),
        stream);
    expect(AddonService.supports(noId), isFalse);
    service.dispose();
  });

  test('add-ons are asked with the IMDb id (movie, episode)', () async {
    final storage = await _storage();
    final service = ArchiveService(storage);
    const stream = ArchiveStream(url: 'https://cdn.example/v.mkv');
    final asked = <String>[];
    await http.runWithClient(() async {
      final movie = service.channelFor(
          _source,
          const ArchiveMeta(
              id: 'tmdb:557',
              type: ArchiveType.movie,
              name: 'Spider-Man',
              imdbId: 'tt0145487'),
          stream);
      final found = await AddonService(storage).search(movie);
      expect(found, hasLength(2));
      final episode = service.channelFor(
          _source,
          const ArchiveMeta(
              id: 'tt0903747', type: ArchiveType.series, name: 'BB'),
          stream,
          episode: const ArchiveVideo(
              id: 'tt0903747:2:3', title: 'Bee', season: 2, episode: 3));
      await AddonService(storage).search(episode);
    }, () => _subtitles(asked));
    expect(asked, [
      '/subtitles/movie/tt0145487.json',
      '/subtitles/series/tt0903747:2:3.json',
    ]);
    service.dispose();
  });

  test('preferred language: flagged, matched online across code styles',
      () async {
    final storage = await _storage(preferred: 'fr');
    final service = ArchiveService(storage);
    final movie = service.channelFor(
        _source,
        const ArchiveMeta(
            id: 'tmdb:557',
            type: ArchiveType.movie,
            name: 'Spider-Man',
            imdbId: 'tt0145487'),
        const ArchiveStream(url: 'https://cdn.example/v.mkv'));
    expect(SubtitleTracks.seriesChoiceFor(storage, movie),
        {'kind': 'embedded', 'lang': 'fr', 'preferred': true});

    final match = await http.runWithClient(
        () => SubtitleTracks.preferredOnline(storage, movie, 'fr'),
        () => _subtitles([]));
    expect(match?.lang, 'fre');

    // An explicit choice wins until the player's row forgets it.
    await SubtitleTracks.rememberForSeries(storage, movie);
    expect(SubtitleTracks.seriesChoiceFor(storage, movie)?['kind'], 'off');
    await SubtitleTracks.forgetForSeries(storage, movie);
    expect(SubtitleTracks.seriesChoiceFor(storage, movie)?['preferred'], true);
    service.dispose();
  });

  // GitHub #47 (willo71): "Stop That Noise" (1935), an old cartoon Cinemeta
  // doesn't list by that name, got the subtitles of "Stop! That! Train!"
  // (2026): the first search result was taken.
  group('a provider movie is matched by name', () {
    Channel film(String id, String name) => Channel(
        id: 'p::$id',
        rawId: id,
        playlistId: 'p',
        name: name,
        group: 'Cartoons',
        onDemand: true,
        url: 'http://host/movie/u/pw/1.mkv');

    MockClient answering(List<Map<String, String>> metas, List<String> asked) =>
        MockClient((r) async {
          if (r.url.host == 'v3-cinemeta.strem.io') {
            return http.Response(jsonEncode({'metas': metas}), 200);
          }
          asked.add(r.url.path);
          return http.Response(
              jsonEncode({
                'subtitles': [
                  {'url': 'https://subs.example/1.srt', 'lang': 'eng'}
                ]
              }),
              200);
        });

    test('only another film found: nothing fetched unasked, the list keeps it',
        () async {
      final storage = await _storage(preferred: 'en');
      final cartoon = film('xt_vod_47', 'EN - Stop That Noise (1935)');
      final asked = <String>[];
      await http.runWithClient(() async {
        expect(await SubtitleTracks.preferredOnline(storage, cartoon, 'en'),
            isNull);
        expect(asked, isEmpty, reason: 'no subtitles request at all');
        // Search online subtitles: the viewer picks, loose as before (the
        // cached guess is not used by itself afterwards).
        expect(await AddonService(storage).search(cartoon), hasLength(1));
        expect(asked, ['/subtitles/movie/tt2026.json']);
        expect(await AddonService(storage).search(cartoon, sureOnly: true),
            isEmpty);
        expect(asked, hasLength(1));
      },
          () => answering([
                {
                  'id': 'tt2026',
                  'name': 'Stop! That! Train!',
                  'releaseInfo': '2026'
                }
              ], asked));
    });

    test('the same name, one year off: taken; twelve years off: refused',
        () async {
      final storage = await _storage(preferred: 'en');
      final asked = <String>[];
      await http.runWithClient(() async {
        final near = film('xt_vod_48', 'The Noise (1935)');
        final found = await SubtitleTracks.preferredOnline(storage, near, 'en');
        expect(found?.matched, 'The Noise! (1936)');
        expect(asked, ['/subtitles/movie/tt1936.json']);
        final far = film('xt_vod_49', '4K: The Noise - 1924');
        expect(
            await SubtitleTracks.preferredOnline(storage, far, 'en'), isNull);
        expect(asked, hasLength(1));
      },
          () => answering([
                {'id': 'tt1999', 'name': 'The Noise', 'releaseInfo': '1999'},
                {'id': 'tt1936', 'name': 'The Noise!', 'releaseInfo': '1936'},
              ], asked));
    });

    test('a name without a year: the same name is enough', () async {
      final storage = await _storage(preferred: 'en');
      final asked = <String>[];
      await http.runWithClient(() async {
        expect(
            await SubtitleTracks.preferredOnline(
                storage, film('xt_vod_50', 'Stop That Noise'), 'en'),
            isNotNull);
        expect(asked, ['/subtitles/movie/tt7.json']);
      },
          () => answering([
                {'id': 'tt9', 'name': 'Stop That Train', 'releaseInfo': '2026'},
                {'id': 'tt7', 'name': 'Stop That Noise', 'releaseInfo': '1935'},
              ], asked));
    });
  });
}
