// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'music_catalog.dart';
import 'music_models.dart';

/// V-Musik settings > Personalize (owner, 2026-12-12: "a user chose the kind
/// of music they want to be shown, by genre or artist or countries even ...
/// Gives new user without a YouTube music or Spotify a good start"): the
/// genres, artists and countries this profile picked. Saved in the music
/// library ([MusicLibrary.taste]), so it is per profile and syncs with it.
///
/// Home builds rows from it while the profile's listening history is thin
/// (`music_home.dart`); history takes over as it grows.
@immutable
class MusicTaste {
  const MusicTaste({
    this.genres = const [],
    this.artists = const [],
    this.countries = const [],
    this.at,
    this.dismissed = false,
    this.moodChips = false,
  });

  static const empty = MusicTaste();

  /// Moods & genres pages ([MusicCollectionKind.mood]: browse id + params).
  final List<MusicCollection> genres;

  /// Artist pages ([MusicCollectionKind.artist]).
  final List<MusicCollection> artists;

  /// Two-letter codes from [chartCountries].
  final List<String> countries;

  /// When the picks were last saved.
  final DateTime? at;

  /// Home's "Make V-Musik yours" was put away (Not now): never shown again
  /// for this profile; Personalize stays in V-Musik settings.
  final bool dismissed;

  /// Home's chips with genres picked: false = My genres (the picks), true =
  /// the service's Moods & genres (owner, 2026-12-12: "the option to toggle
  /// the Mood option or my genre"). Not part of [signature]: no row changes.
  final bool moodChips;

  static const maxGenres = 12;
  static const maxArtists = 40;
  static const maxCountries = 5;

  bool get isEmpty => genres.isEmpty && artists.isEmpty && countries.isEmpty;

  MusicTaste copyWith({
    List<MusicCollection>? genres,
    List<MusicCollection>? artists,
    List<String>? countries,
    DateTime? at,
    bool? dismissed,
    bool? moodChips,
  }) =>
      MusicTaste(
        genres: genres ?? this.genres,
        artists: artists ?? this.artists,
        countries: countries ?? this.countries,
        at: at ?? this.at,
        dismissed: dismissed ?? this.dismissed,
        moodChips: moodChips ?? this.moodChips,
      );

  /// What Home's rows are made from: another value = load them again.
  String get signature => [
        for (final g in genres) 'g:${g.params ?? g.id}',
        for (final a in artists) 'a:${a.id}',
        for (final c in countries) 'c:$c',
      ].join('|');

  Map<String, Object?> toJson() => {
        if (genres.isNotEmpty)
          'g': [
            for (final g in genres)
              {'id': g.id, 't': g.title, if (g.params != null) 'p': g.params}
          ],
        if (artists.isNotEmpty)
          'a': [
            for (final a in artists)
              {
                'id': a.id,
                't': a.title,
                if (a.thumbnail != null) 'th': a.thumbnail,
              }
          ],
        if (countries.isNotEmpty) 'c': countries,
        if (at != null) 'at': at!.millisecondsSinceEpoch ~/ 1000,
        if (dismissed) 'x': true,
        if (moodChips) 'm': true,
      };

  static MusicTaste fromJson(Object? json) {
    if (json is! Map) return empty;
    final at = json['at'];
    final codes = {for (final c in chartCountries) c.code};
    return MusicTaste(
      genres: [
        for (final g in (json['g'] as List?) ?? const [])
          if (g is Map && g['id'] is String)
            MusicCollection(
                id: g['id'] as String,
                kind: MusicCollectionKind.mood,
                title: '${g['t'] ?? ''}',
                params: g['p'] is String ? g['p'] as String : null)
      ].take(maxGenres).toList(),
      artists: [
        for (final a in (json['a'] as List?) ?? const [])
          if (a is Map && a['id'] is String)
            MusicCollection(
                id: a['id'] as String,
                kind: MusicCollectionKind.artist,
                title: '${a['t'] ?? ''}',
                thumbnail: a['th'] is String ? a['th'] as String : null)
      ].take(maxArtists).toList(),
      countries: [
        for (final c in (json['c'] as List?) ?? const [])
          if (c is String && codes.contains(c)) c
      ].take(maxCountries).toList(),
      at: at is int ? DateTime.fromMillisecondsSinceEpoch(at * 1000) : null,
      dismissed: json['x'] == true,
      moodChips: json['m'] == true,
    );
  }

  /// The countries the music service has charts for (its Charts page's own
  /// country menu, 2026-12-12). English names: proper nouns people know in
  /// any language, like Free guides' list; shown with their flag.
  static const chartCountries = <({String code, String name})>[
    (code: 'AR', name: 'Argentina'),
    (code: 'AU', name: 'Australia'),
    (code: 'AT', name: 'Austria'),
    (code: 'BE', name: 'Belgium'),
    (code: 'BO', name: 'Bolivia'),
    (code: 'BR', name: 'Brazil'),
    (code: 'CA', name: 'Canada'),
    (code: 'CL', name: 'Chile'),
    (code: 'CO', name: 'Colombia'),
    (code: 'CR', name: 'Costa Rica'),
    (code: 'CZ', name: 'Czechia'),
    (code: 'DK', name: 'Denmark'),
    (code: 'DO', name: 'Dominican Republic'),
    (code: 'EC', name: 'Ecuador'),
    (code: 'EG', name: 'Egypt'),
    (code: 'SV', name: 'El Salvador'),
    (code: 'EE', name: 'Estonia'),
    (code: 'FI', name: 'Finland'),
    (code: 'FR', name: 'France'),
    (code: 'DE', name: 'Germany'),
    (code: 'GT', name: 'Guatemala'),
    (code: 'HN', name: 'Honduras'),
    (code: 'HK', name: 'Hong Kong'),
    (code: 'HU', name: 'Hungary'),
    (code: 'IS', name: 'Iceland'),
    (code: 'IN', name: 'India'),
    (code: 'ID', name: 'Indonesia'),
    (code: 'IE', name: 'Ireland'),
    (code: 'IL', name: 'Israel'),
    (code: 'IT', name: 'Italy'),
    (code: 'JP', name: 'Japan'),
    (code: 'KE', name: 'Kenya'),
    (code: 'LU', name: 'Luxembourg'),
    (code: 'MY', name: 'Malaysia'),
    (code: 'MX', name: 'Mexico'),
    (code: 'NL', name: 'Netherlands'),
    (code: 'NZ', name: 'New Zealand'),
    (code: 'NI', name: 'Nicaragua'),
    (code: 'NG', name: 'Nigeria'),
    (code: 'NO', name: 'Norway'),
    (code: 'PA', name: 'Panama'),
    (code: 'PY', name: 'Paraguay'),
    (code: 'PE', name: 'Peru'),
    (code: 'PH', name: 'Philippines'),
    (code: 'PL', name: 'Poland'),
    (code: 'PT', name: 'Portugal'),
    (code: 'RO', name: 'Romania'),
    (code: 'RU', name: 'Russia'),
    (code: 'SA', name: 'Saudi Arabia'),
    (code: 'RS', name: 'Serbia'),
    (code: 'SG', name: 'Singapore'),
    (code: 'ZA', name: 'South Africa'),
    (code: 'KR', name: 'South Korea'),
    (code: 'ES', name: 'Spain'),
    (code: 'SE', name: 'Sweden'),
    (code: 'CH', name: 'Switzerland'),
    (code: 'TW', name: 'Taiwan'),
    (code: 'TZ', name: 'Tanzania'),
    (code: 'TH', name: 'Thailand'),
    (code: 'TR', name: 'Turkey'),
    (code: 'UG', name: 'Uganda'),
    (code: 'UA', name: 'Ukraine'),
    (code: 'AE', name: 'United Arab Emirates'),
    (code: 'GB', name: 'United Kingdom'),
    (code: 'US', name: 'United States'),
    (code: 'UY', name: 'Uruguay'),
    (code: 'VN', name: 'Vietnam'),
    (code: 'ZW', name: 'Zimbabwe'),
  ];

  static String countryName(String code) =>
      chartCountries.where((c) => c.code == code).firstOrNull?.name ?? code;

  /// The flag emoji of a two-letter code.
  static String flagOf(String code) => String.fromCharCodes(
      code.toUpperCase().codeUnits.map((c) => 0x1F1E6 + c - 0x41));
}

/// Personalize's suggestions, from the music in use ([MusicCatalog.current]:
/// YouTube Music signed out on Android / computers, the V-Musik server on
/// Apple), so a kids profile's safety mode applies to them too.
class MusicTasteSuggest {
  MusicTasteSuggest({MusicCatalog? catalog}) : _given = catalog;

  final MusicCatalog? _given;
  MusicCatalog get _music => _given ?? MusicCatalog.current;

  /// Pages asked once while Personalize is open.
  final _pages = <String, Future<MusicPage?>>{};
  final _charts = <String, Future<List<MusicShelf>>>{};

  /// Every mood & genre button (Rock, Hip-hop, K-Pop, Chill...).
  Future<List<MusicCollection>> genres() => _music.moods();

  Future<MusicPage?> _page(String id, {String? params}) =>
      _pages.putIfAbsent('$id|${params ?? ''}', () async {
        try {
          return await _music.page(id, params: params);
        } on MusicUnavailable {
          _pages.remove('$id|${params ?? ''}');
          return null;
        }
      });

  Future<List<MusicShelf>> _chartsOf(String country) =>
      _charts.putIfAbsent(country, () async {
        try {
          return await _music.charts(country: country);
        } on MusicUnavailable {
          _charts.remove(country);
          return const [];
        }
      });

  /// Artists for [taste]'s genres and countries: the artists of each
  /// genre's songs (a genre page lists no artists of its own) and each
  /// country's top artists, taken in turns so every pick shows near the top.
  /// Without genre or country: the top artists where the device is.
  Future<List<MusicCollection>> artistsFor(MusicTaste taste,
      {int count = 60}) async {
    final sources = <Future<List<MusicCollection>>>[
      for (final g in taste.genres.take(6))
        _page(g.id, params: g.params).then(genreArtists),
      for (final c in taste.countries) _chartsOf(c).then(chartArtists),
    ];
    if (sources.isEmpty) {
      sources.add(() async {
        try {
          return chartArtists(await _music.charts());
        } on MusicUnavailable {
          return const <MusicCollection>[];
        }
      }());
    }
    final lists = await Future.wait(sources);
    final picked = {for (final a in taste.artists) a.id};
    return interleave(lists, skip: picked, count: count);
  }

  /// Artists like [artistId] (its page's "Fans might also like").
  Future<List<MusicCollection>> relatedTo(String artistId,
      {int count = 8}) async {
    final page = await _page(artistId);
    if (page == null) return const [];
    return relatedArtists(page).take(count).toList();
  }

  /// Artists found by name.
  Future<List<MusicCollection>> search(String query) async {
    final q = query.trim();
    if (q.isEmpty) return const [];
    final results = await _music.search(q);
    return [
      if (results.top case final MusicCollection top
          when top.kind == MusicCollectionKind.artist)
        top,
      for (final a in results.artists)
        if (a.id != (results.top as MusicCollection?)?.id) a,
    ];
  }
}

/// A genre page's artists: those of its songs, most songs first.
List<MusicCollection> genreArtists(MusicPage? page) {
  if (page == null) return const [];
  final count = <String, int>{};
  final first = <String, MusicCollection>{};
  final songs = [
    ...page.tracks,
    for (final s in page.shelves) ...s.items.whereType<MusicTrack>(),
  ];
  for (final t in songs) {
    for (final a in t.artists) {
      final id = a.id;
      if (id == null || !id.startsWith('UC') || a.name.isEmpty) continue;
      count[id] = (count[id] ?? 0) + 1;
      first.putIfAbsent(
          id,
          () => MusicCollection(
              id: id,
              kind: MusicCollectionKind.artist,
              title: a.name,
              // A genre page has no artist pictures: their song's cover.
              thumbnail: t.thumbnailAt(226)));
    }
  }
  final ids = first.keys.toList()
    ..sort((a, b) => count[b]!.compareTo(count[a]!));
  return [for (final id in ids) first[id]!];
}

/// A charts page's top artists.
List<MusicCollection> chartArtists(List<MusicShelf> shelves) => [
      for (final s in shelves)
        for (final item in s.items)
          if (item is MusicCollection &&
              item.kind == MusicCollectionKind.artist)
            item
    ];

/// A charts page's chart playlists (Top 100, Trending...).
List<MusicCollection> chartPlaylists(List<MusicShelf> shelves) => [
      for (final s in shelves)
        for (final item in s.items)
          if (item is MusicCollection &&
              item.kind == MusicCollectionKind.playlist)
            item
    ];

/// An artist page's related artists: its shelf of artist cards.
List<MusicCollection> relatedArtists(MusicPage page) {
  for (final s in page.shelves.reversed) {
    final artists = [
      for (final item in s.items)
        if (item is MusicCollection && item.kind == MusicCollectionKind.artist)
          item
    ];
    if (artists.isNotEmpty && artists.length == s.items.length) return artists;
  }
  return const [];
}

/// One of each list in turn, each item once, [skip] left out.
List<MusicCollection> interleave(List<List<MusicCollection>> lists,
    {Set<String> skip = const {}, int count = 60}) {
  final out = <MusicCollection>[];
  final seen = {...skip};
  for (var i = 0; out.length < count; i++) {
    var any = false;
    for (final list in lists) {
      if (i >= list.length) continue;
      any = true;
      if (seen.add(list[i].id)) out.add(list[i]);
      if (out.length >= count) break;
    }
    if (!any) break;
  }
  return out;
}
