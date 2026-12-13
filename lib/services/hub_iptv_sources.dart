import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/archive_models.dart';
import '../models/channel.dart';
import '../models/xtream_series.dart';
import '../utils/display_title.dart';
import 'archive_discovery_service.dart';
import 'playlist_manager.dart';
import 'playlist_user_agent.dart';

/// Media Hub's Sources list can also offer the same movie / episode from
/// the viewer's IPTV playlists (Settings > Player > Movies & TV Shows >
/// IPTV copies in Sources; asked for by a Plex user, 2026-11-20). Plugged
/// into `ArchiveService.searchStreams` as one more source ([ArchiveService
/// .iptvStreams]), so the picker, Resume, Next episode and the player's
/// Sources tab treat it like any add-on.
///
/// A copy matches by TMDB id when both sides have one (a different id
/// rules it out), else by cleaned title ([ArchiveDiscoveryService
/// .titleKey]) and year (one year apart at most) when both have a year:
/// the year in the provider's own title first ([copyYear]). Only enabled
/// playlists, through the viewer-aware searches (a restricted profile never
/// sees a hidden group's titles here either), and only movies from a
/// category the provider still lists ([copyMismatch]).
class HubIptvSources {
  HubIptvSources(this._playlists);

  final PlaylistManager _playlists;

  /// Copies offered at most, per title.
  static const maxCopies = 8;

  /// The copies offered in this run: address -> playlist. A copy plays its
  /// playlist's address as is, as a Media Hub title.
  static final _copyOf = <String, String>{};

  /// The playlist whose file [url] is, when it was offered as a copy; null =
  /// not one.
  static String? playlistOfCopy(String url) => _copyOf[url];

  @visibleForTesting
  static void debugCopy(String url, String playlistId) =>
      _copyOf[url] = playlistId;

  /// Shows whose episode lists are fetched at most (one request each).
  static const maxShows = 4;

  Future<List<ArchiveStream>> streams(
      ArchiveMeta meta, ArchiveVideo? episode, bool Function() active) async {
    final query = cleanDisplayTitle(meta.name).trim();
    if (query.isEmpty) return const [];
    final ids = [for (final p in _playlists.shownProfiles) p.id];
    if (ids.isEmpty) return const [];
    final names = {for (final p in _playlists.profiles) p.id: p.name};
    final tmdb = tmdbOf(meta);
    final year = yearOf(meta.year);
    final key = ArchiveDiscoveryService.titleKey(meta.name);
    final copies = <Channel>[];
    if (meta.type == ArchiveType.movie) {
      final listed = {
        for (final id in ids) id: _playlists.listedVodCategories(id),
      };
      final rows = await _playlists.searchVisibleVod(query, ids, limit: 60);
      final turnedDown = <String, int>{};
      final sameTitle = <String>[];
      for (final c in rows) {
        final why = copyMismatch(
            key: key,
            tmdb: tmdb,
            year: year,
            copy: c,
            listed: listed[c.playlistId]);
        if (why == null) {
          copies.add(c);
        } else {
          turnedDown[why] = (turnedDown[why] ?? 0) + 1;
        }
        // Stream ids (no titles): which rows of this title were kept and
        // why the others weren't (cillfog, LOG-66V8L3: both kept copies
        // answered 404 while Movies played the film).
        if ((why != 'other title' || startsLike(c.name, key)) &&
            sameTitle.length < 8) {
          sameTitle.add('${c.rawId} ${why ?? 'kept'} '
              '(title year ${_yearInName(c.name) ?? '-'}, '
              'date year ${c.knownYear ?? '-'})');
        }
      }
      // Counts only (no titles): why a title the Movies tab plays found no
      // copy here (cillfog, LOG-ZDAGD9).
      debugPrint('HubIptvSources: movie ${rows.length} found, '
          '${copies.length} kept'
          '${turnedDown.isEmpty ? '' : ', turned down: ${turnedDown.entries.map((e) => '${e.value} ${e.key}').join(', ')}'}'
          '${tmdb == null ? ', no TMDB id' : ''}${year == null ? ', no year' : ''}');
      if (sameTitle.isNotEmpty) {
        debugPrint('HubIptvSources: same title: ${sameTitle.join('; ')}');
      }
    } else {
      if (episode == null) return const [];
      final rows = await _playlists.searchVisibleSeries(query, ids, limit: 60);
      final shows = <XtreamSeries>[
        for (final s in rows)
          if (matches(
              key: key,
              tmdb: tmdb,
              year: year,
              name: s.name,
              otherTmdb: s.tmdbId,
              otherYear: copyYear(s.name, s.knownYear)))
            s,
      ].take(maxShows);
      final found = await Future.wait([
        for (final show in shows)
          _playlists
              .loadSeriesEpisodes(show)
              .timeout(const Duration(seconds: 15))
              .then<Channel?>((r) {
            for (final c in r.episodes[episode.season] ?? const <Channel>[]) {
              final number = r.details?.episodes[c.id]?.episodeNumber ??
                  episodeInName(c.name);
              if (number == episode.episode) return c;
            }
            return null;
          }).catchError((Object e) {
            debugPrint(
                'HubIptvSources: ${show.playlistId} episodes failed: $e');
            return null;
          }),
      ]);
      copies.addAll(found.whereType<Channel>());
    }
    if (!active()) return const [];
    final seen = <String>{};
    for (final c in copies) {
      _copyOf[c.url] = c.playlistId;
    }
    return [
      for (final c in copies)
        if (c.url.isNotEmpty && seen.add(c.url))
          ArchiveStream(
            url: c.url,
            name: ['IPTV', ...qualityTagsOf(c.name)].join(' '),
            title: [
              c.name,
              if (names[c.playlistId] case final playlist?) playlist,
            ].join('\n'),
            // Its playlist's User-Agent goes with it (PlaylistUserAgent).
            requestHeaders: PlaylistUserAgent.instance.channelHeaders(c),
          ),
    ].take(maxCopies).toList();
  }

  /// [meta]'s TMDB id from a `tmdb:123` id (AIOMetadata and the like).
  static String? tmdbOf(ArchiveMeta meta) =>
      RegExp(r'^tmdb:(\d+)').firstMatch(meta.id)?.group(1);

  /// The first year in "2022", "2019–2023" or "2022-05-01".
  static int? yearOf(String? text) {
    final m = RegExp(r'(19|20)\d{2}').firstMatch(text ?? '');
    return m == null ? null : int.parse(m.group(0)!);
  }

  /// The episode number in "S1E3 — Title" (the app's own episode names) or
  /// a provider's "S01E03" / "1x03", when the details don't give one.
  @visibleForTesting
  static int? episodeInName(String name) {
    final m =
        RegExp(r'(?:[Ss]\d{1,3}\s*[Ee]|\b\d{1,2}x)(\d{1,4})').firstMatch(name);
    return m == null ? null : int.parse(m.group(1)!);
  }

  /// [mismatch] for one catalog movie, plus where it sits: a movie in a
  /// category the provider no longer lists ([listed]; null = not known, as
  /// for M3U playlists, whose import drops removed titles itself) is a
  /// leftover. An Xtream category the provider stops listing keeps its rows
  /// in the catalog database, never updated again, so its links can be
  /// gone while the Movies tab (which shows only listed categories) plays
  /// the film from another row (cillfog, LOG-66V8L3: HTTP 404).
  @visibleForTesting
  static String? copyMismatch({
    required String key,
    required String? tmdb,
    required int? year,
    required Channel copy,
    required Set<String>? listed,
  }) {
    final why = mismatch(
        key: key,
        tmdb: tmdb,
        year: year,
        name: copy.name,
        otherTmdb: copy.tmdbId,
        otherYear: copyYear(copy.name, copy.knownYear));
    if (why != null) return why;
    if (listed != null && !listed.contains(copy.group)) {
      return 'unlisted category';
    }
    return null;
  }

  /// A catalog title's year: the provider's own (in the title) first, then
  /// [known] (`knownYear`: the provider list's year, else the stored release
  /// date, which can be a TMDB stamp of another film carried across content
  /// updates, `CatalogDatabase._keptValues`).
  @visibleForTesting
  static int? copyYear(String name, int? known) => _yearInName(name) ?? known;

  /// A year the provider put in brackets: "Violent Night (2022)".
  static int? _yearInName(String name) {
    final m = RegExp(r'[(\[]((19|20)\d{2})[)\]]').firstMatch(name);
    return m == null ? null : int.parse(m.group(1)!);
  }

  @visibleForTesting
  static bool matches({
    required String key,
    required String? tmdb,
    required int? year,
    required String name,
    required String? otherTmdb,
    required int? otherYear,
  }) =>
      mismatch(
          key: key,
          tmdb: tmdb,
          year: year,
          name: name,
          otherTmdb: otherTmdb,
          otherYear: otherYear) ==
      null;

  /// Why [name] isn't the same title: `other TMDB id`, `other title`,
  /// `other year`; null = it is. Titles compare without their spaces too:
  /// a provider's "Spiderman: Brand New Day" is "Spider-Man: Brand New Day"
  /// (folded "spiderman ..." vs "spider man ..."); the year still decides.
  @visibleForTesting
  static String? mismatch({
    required String key,
    required String? tmdb,
    required int? year,
    required String name,
    required String? otherTmdb,
    required int? otherYear,
  }) {
    final other = otherTmdb?.trim();
    if (tmdb != null && other != null && other.isNotEmpty) {
      return other == tmdb ? null : 'other TMDB id';
    }
    if (key.isEmpty) return 'other title';
    final theirs = ArchiveDiscoveryService.titleKey(name);
    var theirYear = otherYear;
    if (!_sameKey(theirs, key)) {
      // "The Odyssey 2026" / "EN - The Odyssey - 2026": a bare year after
      // the title (cleanDisplayTitle only drops "(2026)"). Only when the
      // rest is the title, so "Blade Runner 2049" stays another film
      // (cillfog, LOG-DJBEBQ: the copy the Movies tab plays was turned
      // down as "other title", only two dead "(2026)" leftovers matched).
      // Only with a known year to check it against: without one, "Blade
      // Runner 2049" would pass as "Blade Runner".
      final bare = year == null ? null : _trailingYear.firstMatch(theirs);
      if (bare == null || !_sameKey(bare.group(1)!, key)) {
        return 'other title';
      }
      theirYear = int.parse(bare.group(2)!);
    }
    return year == null || theirYear == null || (year - theirYear).abs() <= 1
        ? null
        : 'other year';
  }

  /// Folded titles that are the same, also without spaces ("Spiderman" =
  /// "spider man").
  static bool _sameKey(String a, String b) =>
      a == b || a.replaceAll(' ', '') == b.replaceAll(' ', '');

  /// A folded title ending in a bare year: "the odyssey 2026".
  static final _trailingYear = RegExp(r'^(.+) ((?:19|20)\d{2})$');

  /// Whether a folded catalog title starts like [key]: a near miss worth
  /// naming in the log ("other title" rows are otherwise left out).
  static bool startsLike(String name, String key) =>
      key.isNotEmpty &&
      ArchiveDiscoveryService.titleKey(name)
          .replaceAll(' ', '')
          .startsWith(key.replaceAll(' ', ''));
}
