// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../l10n/l10n.dart';
import 'music_library.dart';
import 'music_models.dart';
import 'ytm_account.dart';
import 'music_server_catalog.dart';
import 'music_catalog.dart';
import 'music_taste.dart';

/// An artist the viewer plays a lot: a station of their music.
typedef MusicStation = ({MusicArtistRef artist, MusicTrack seed, int plays});

/// V-Musik's Home (owner: "Keep it organic with quick picks (based on
/// history)"): rows made from what this profile played, then YouTube
/// Music's own signed-out shelves. A profile signed in to YouTube Music
/// (V-Musik settings) gets the account's own Home instead ([signedIn]): its
/// Quick picks, Listen again and mixes.
@immutable
class MusicHomeData {
  const MusicHomeData({
    this.quickPicks = const [],
    this.listenAgain = const [],
    this.forgotten = const [],
    this.stations = const [],
    this.youtube = const [],
    this.moods = const [],
    this.signedIn = false,
    this.tasteStations = const [],
    this.tasteShelves = const [],
    this.picksFromTaste = false,
    this.tastePrompt = false,
    this.morePicks,
  });

  /// Songs that go with what was played lately, not heard in 2 days.
  final List<MusicTrack> quickPicks;

  /// Played most lately.
  final List<MusicTrack> listenAgain;

  /// Played a lot, not for 3 weeks.
  final List<MusicTrack> forgotten;
  final List<MusicStation> stations;

  /// YouTube Music's start page (new and popular music where you are).
  final List<MusicShelf> youtube;

  /// Moods & genres (Relax, Workout...).
  final List<MusicCollection> moods;

  /// [youtube] is the signed-in account's own Home.
  final bool signedIn;

  /// Personalize's rows ([MusicTaste]): stations of the picked artists, the
  /// picked genres' playlists, the picked countries' charts. All of them
  /// while the listening history is thin, a couple once it grows or with an
  /// account's own Home.
  final List<MusicStation> tasteStations;
  final List<MusicShelf> tasteShelves;

  /// [quickPicks] come from the picks alone (nothing played yet).
  final bool picksFromTaste;

  /// A new listener (nothing played, no account, no picks): Home offers
  /// "Make V-Musik yours" (never a wall: Not now puts it away).
  final bool tastePrompt;

  /// The same Home with Personalize's rows, once their pages came (null:
  /// they are already in, or there are none). Home shows this answer first.
  final Future<MusicHomeData?>? morePicks;

  MusicHomeData copyWithPicks({
    List<MusicTrack>? quickPicks,
    bool? picksFromTaste,
    List<MusicStation>? stations,
    List<MusicShelf>? shelves,
    Future<MusicHomeData?>? more,
  }) =>
      MusicHomeData(
        quickPicks: quickPicks ?? this.quickPicks,
        listenAgain: listenAgain,
        forgotten: forgotten,
        stations: this.stations,
        youtube: youtube,
        moods: moods,
        signedIn: signedIn,
        tasteStations: stations ?? tasteStations,
        tasteShelves: shelves ?? tasteShelves,
        picksFromTaste: picksFromTaste ?? this.picksFromTaste,
        tastePrompt: tastePrompt,
        morePicks: more,
      );

  bool get organic =>
      quickPicks.isNotEmpty || listenAgain.isNotEmpty || forgotten.isNotEmpty;
}

class MusicHome {
  MusicHome({
    MusicCatalog? ytm,
    MusicLibrary? Function()? library,
    YtmSignIn? Function()? account,
    DateTime Function()? now,
    math.Random? random,
    MusicTaste Function()? taste,
  })  : _given = ytm,
        _taste = taste,
        _library = library ?? (() => MusicLibrary.instance),
        _account = account ?? (() => YtmAccounts.instance.active),
        _now = now ?? DateTime.now,
        _random = random ?? math.Random();

  static final instance = MusicHome();

  final MusicCatalog? _given;
  MusicCatalog get _ytm => _given ?? MusicCatalog.current;
  final MusicLibrary? Function() _library;
  final MusicTaste Function()? _taste;
  final YtmSignIn? Function() _account;
  final DateTime Function() _now;
  final math.Random _random;

  final _radios = <String, ({DateTime at, List<MusicTrack> songs})>{};

  /// YouTube Music's Home, and whose ([YtmSignIn.key], '' signed out).
  ({DateTime at, List<MusicShelf> shelves, String owner})? _youtube;
  ({DateTime at, List<MusicCollection> moods})? _moods;
  ({DateTime at, String sig, TasteHome home})? _tasteKept;
  ({String sig, Future<TasteHome> home})? _tasteRunning;

  /// Fewer distinct songs than this in 60 days = a thin history: the picks
  /// fill Quick picks and keep all their rows.
  static const thinHistory = 15;

  /// Everything Home shows. Parts YouTube Music didn't answer are empty.
  ///
  /// [waitForPicks]: Personalize's rows are in the answer (tests); else they
  /// come later through [MusicHomeData.morePicks] unless kept from before.
  Future<MusicHomeData> load(
      {bool refresh = false, bool waitForPicks = false}) async {
    final account = _account();
    final music = _ytm;
    // Apple: the box's address and this login (another box or profile is
    // another Home); its profile's account counts as signed in.
    final owner = music is ServerMusicCatalog
        ? 'box:${music.base}|${music.token}'
        : account?.key ?? '';
    final youtube = _serviceHome(refresh, owner);
    final moods = _moodList();
    final taste = _taste?.call() ?? _library()?.taste ?? MusicTaste.empty;
    // The picks' rows never hold Home up (Julius' review): kept ones are
    // used at once; else Home shows without them and [MusicHomeData.morePicks]
    // brings the whole Home again once they came (one rebuild).
    final kept = taste.isEmpty ? null : _keptTaste(taste, refresh: refresh);
    final pending = taste.isEmpty || kept != null
        ? null
        : _tasteHome(taste, refresh: refresh);
    final ready = waitForPicks && pending != null ? await pending : kept;
    if (account != null || music is ServerMusicCatalog) {
      // Signed in: the account's own Home (YouTube Music's Quick picks know
      // all its listening). Rows made here only when that Home didn't come.
      // The picks add two rows at most, after its first shelves.
      final shelves = await youtube;
      if ((account != null || music.signedIn) && shelves.isNotEmpty) {
        final base =
            MusicHomeData(youtube: shelves, moods: await moods, signedIn: true);
        MusicHomeData withPicks(TasteHome? home) => base.copyWithPicks(
            stations: home?.few.stations ?? const [],
            shelves: home?.few.shelves ?? const []);
        return pending == null || waitForPicks
            ? withPicks(ready)
            : base.copyWithPicks(
                more: pending.then<MusicHomeData?>(
                    (home) => home.isEmpty ? null : withPicks(home)));
      }
    }
    final plays = _library()?.plays ?? const <MusicPlay>[];
    final now = _now();
    final history = await quickPicks(plays, refresh: refresh);
    final thin = distinctRecent(plays, now) < thinHistory;
    final base = MusicHomeData(
      quickPicks: history,
      listenAgain: listenAgain(plays, now),
      forgotten: forgottenFavourites(plays, now),
      stations: stations(plays, now),
      youtube: await youtube,
      moods: await moods,
      tastePrompt: taste.isEmpty && !taste.dismissed && plays.isEmpty,
    );
    MusicHomeData withPicks(TasteHome? home) {
      if (home == null) return base;
      var quick = history;
      var fromTaste = false;
      if (thin) {
        // History first, the picks' songs after it, up to 20.
        final taken = {
          for (final t in quick) t.videoId,
          for (final p in plays)
            if (now.difference(p.at) < const Duration(days: 2)) p.track.videoId
        };
        fromTaste = quick.isEmpty && home.songs.isNotEmpty;
        quick = [
          ...quick,
          for (final t in home.songs)
            if (taken.add(t.videoId)) t
        ].take(20).toList();
      }
      final rows = thin ? home : home.few;
      return base.copyWithPicks(
          quickPicks: quick,
          picksFromTaste: fromTaste,
          stations: rows.stations,
          shelves: rows.shelves);
    }

    if (pending == null || waitForPicks) return withPicks(ready);
    return base.copyWithPicks(
        more: pending.then<MusicHomeData?>(
            (home) => home.isEmpty ? null : withPicks(home)));
  }

  /// The picks' rows kept from an earlier load (6 hours, the same picks).
  TasteHome? _keptTaste(MusicTaste taste, {bool refresh = false}) {
    final kept = _tasteKept;
    if (refresh ||
        kept == null ||
        kept.sig != taste.signature ||
        _now().difference(kept.at) >= const Duration(hours: 6)) {
      return null;
    }
    return kept.home;
  }

  /// Home's rows from the picks, kept 6 hours (or until the picks change):
  /// up to 8 artists' pages (top songs, station), 4 genres' pages
  /// (playlists, songs) and 3 countries' charts, [maxAsked] at a time.
  /// One load of them at a time: a second load while they come shares it.
  Future<TasteHome> _tasteHome(MusicTaste taste, {bool refresh = false}) {
    if (_keptTaste(taste, refresh: refresh) case final kept?) {
      return Future.value(kept);
    }
    final running = _tasteRunning;
    if (running != null && running.sig == taste.signature) {
      return running.home;
    }
    final home = _askTaste(taste);
    _tasteRunning = (sig: taste.signature, home: home);
    unawaited(home.whenComplete(() {
      if (identical(_tasteRunning?.home, home)) _tasteRunning = null;
    }));
    return home;
  }

  /// At most this many of the picks' pages asked at once.
  static const maxAsked = 4;

  Future<TasteHome> _askTaste(MusicTaste taste) async {
    final music = _ytm;
    Future<MusicPage?> page(String id, {String? params}) async {
      try {
        return await music.page(id, params: params);
      } on MusicUnavailable {
        return null;
      }
    }

    Future<List<MusicShelf>> chart(String country) async {
      try {
        return await music.charts(country: country);
      } on MusicUnavailable {
        return const [];
      }
    }

    final artists = taste.artists.take(8).toList();
    final genres = taste.genres.take(4).toList();
    final countries = taste.countries.take(3).toList();
    final answers = await inTurns<Object?>([
      for (final a in artists) () => page(a.id),
      for (final g in genres) () => page(g.id, params: g.params),
      for (final c in countries) () => chart(c),
    ], maxAsked);
    final home = tasteHomeOf(
        artists: artists,
        artistPages: answers.take(artists.length).cast<MusicPage?>().toList(),
        genres: genres,
        genrePages: answers
            .skip(artists.length)
            .take(genres.length)
            .cast<MusicPage?>()
            .toList(),
        countries: countries,
        charts: answers
            .skip(artists.length + genres.length)
            .cast<List<MusicShelf>>()
            .toList());
    // Nothing answered: not kept, the next load asks again.
    if (home.stations.isNotEmpty || home.shelves.isNotEmpty) {
      _tasteKept = (at: _now(), sig: taste.signature, home: home);
    }
    return home;
  }

  Future<List<MusicShelf>> _serviceHome(bool refresh, String owner) async {
    final kept = _youtube?.owner == owner ? _youtube : null;
    // The account's Home changes with what it plays: kept 15 minutes.
    final keep = owner.isEmpty || (owner.startsWith('box:') && !_ytm.signedIn)
        ? const Duration(hours: 1)
        : const Duration(minutes: 15);
    if (!refresh && kept != null && _now().difference(kept.at) < keep) {
      return kept.shelves;
    }
    try {
      final shelves = await _ytm.home();
      _youtube = (at: _now(), shelves: shelves, owner: owner);
      return shelves;
    } on MusicUnavailable {
      return kept?.shelves ?? const [];
    }
  }

  Future<List<MusicCollection>> _moodList() async {
    final kept = _moods;
    if (kept != null &&
        _now().difference(kept.at) < const Duration(hours: 12)) {
      return kept.moods;
    }
    try {
      final moods = await _ytm.moods();
      _moods = (at: _now(), moods: moods);
      return moods;
    } on MusicUnavailable {
      return kept?.moods ?? const [];
    }
  }

  /// Seeds: the 3 songs played most lately and one more from further down
  /// (variety); each seed's YouTube Music radio, taken in turns, without
  /// the seeds and without songs heard in the last 2 days. 20 songs.
  Future<List<MusicTrack>> quickPicks(List<MusicPlay> plays,
      {bool refresh = false}) async {
    if (plays.isEmpty) return const [];
    final now = _now();
    final weights = recentWeights([
      for (final p in plays)
        if (now.difference(p.at) < const Duration(days: 60)) p
    ], now);
    if (weights.isEmpty) return const [];
    final ranked = weights.keys.toList()
      ..sort((a, b) => weights[b]!.compareTo(weights[a]!));
    final seeds = ranked.take(3).toList();
    if (ranked.length > 3) {
      final rest = ranked.sublist(3, math.min(ranked.length, 15));
      seeds.add(rest[_random.nextInt(rest.length)]);
    }
    final heard = {
      for (final p in plays)
        if (now.difference(p.at) < const Duration(days: 2)) p.track.videoId
    };
    final radios = await Future.wait([
      for (final id in seeds) _radioOf(id, refresh: refresh),
    ]);
    final out = <MusicTrack>[];
    final taken = {...seeds, ...heard};
    for (var round = 0; out.length < 20; round++) {
      var any = false;
      for (final radio in radios) {
        if (round >= radio.length) continue;
        any = true;
        final song = radio[round];
        if (taken.add(song.videoId)) out.add(song);
        if (out.length >= 20) break;
      }
      if (!any) break;
    }
    return out;
  }

  /// [videoId]'s radio (kept 3 h): Radio's "For you" sections.
  Future<List<MusicTrack>> radioFor(String videoId) => _radioOf(videoId);

  Future<List<MusicTrack>> _radioOf(String videoId,
      {bool refresh = false}) async {
    final kept = _radios[videoId];
    if (!refresh &&
        kept != null &&
        _now().difference(kept.at) < const Duration(hours: 3)) {
      return kept.songs;
    }
    try {
      final radio = await _ytm.radio(videoId);
      _radios[videoId] = (at: _now(), songs: radio.tracks);
      return radio.tracks;
    } on MusicUnavailable {
      return kept?.songs ?? const [];
    }
  }

  @visibleForTesting
  void debugReset() {
    _radios.clear();
    _youtube = null;
    _moods = null;
    _tasteKept = null;
    _tasteRunning = null;
  }
}

/// [jobs] run [at] a time at most; the answers in the jobs' order.
Future<List<T>> inTurns<T>(List<Future<T> Function()> jobs, int at) async {
  final out = List<T?>.filled(jobs.length, null);
  var next = 0;
  Future<void> worker() async {
    while (next < jobs.length) {
      final i = next++;
      out[i] = await jobs[i]();
    }
  }

  await Future.wait([for (var w = 0; w < at && w < jobs.length; w++) worker()]);
  return out.cast<T>();
}

/// Home's rows made from Personalize's picks.
@immutable
class TasteHome {
  const TasteHome(
      {this.stations = const [],
      this.shelves = const [],
      this.songs = const []});

  /// The picked artists' stations (their Mix).
  final List<MusicStation> stations;

  /// The picked genres' playlists, then the picked countries' charts.
  final List<MusicShelf> shelves;

  /// Songs for Quick picks: the artists' top songs and the genres' songs, in
  /// turns.
  final List<MusicTrack> songs;

  /// What stays once history has grown (or beside an account's Home): the
  /// stations and the first genre / country row.
  bool get isEmpty => stations.isEmpty && shelves.isEmpty && songs.isEmpty;

  TasteHome get few =>
      TasteHome(stations: stations, shelves: shelves.take(1).toList());
}

/// [TasteHome] from the pages asked ([artistPages] / [genrePages] in the
/// order of [artists] / [genres]; null = didn't answer).
TasteHome tasteHomeOf({
  required List<MusicCollection> artists,
  required List<MusicPage?> artistPages,
  required List<MusicCollection> genres,
  required List<MusicPage?> genrePages,
  required List<String> countries,
  required List<List<MusicShelf>> charts,
}) {
  final stationList = <MusicStation>[];
  final songLists = <List<MusicTrack>>[];
  for (final (i, page) in artistPages.indexed) {
    if (page == null || page.tracks.isEmpty) continue;
    stationList.add((
      artist: MusicArtistRef(artists[i].title, artists[i].id),
      seed: page.tracks.first,
      plays: 0,
    ));
    songLists.add(page.tracks.take(5).toList());
  }
  final shelves = <MusicShelf>[];
  for (final (i, page) in genrePages.indexed) {
    if (page == null) continue;
    final songs = [
      ...page.tracks,
      for (final s in page.shelves) ...s.items.whereType<MusicTrack>(),
    ].where((t) => !t.isVideo).take(10).toList();
    if (songs.isNotEmpty) songLists.add(songs);
    final playlists = [
      for (final s in page.shelves)
        for (final item in s.items)
          if (item is MusicCollection &&
              item.kind == MusicCollectionKind.playlist)
            item
    ].take(15).toList();
    if (playlists.isEmpty) continue;
    final title = page.title.isNotEmpty ? page.title : genres[i].title;
    shelves.add(MusicShelf(title, playlists));
  }
  for (final (i, chart) in charts.indexed) {
    final items = <Object>[
      for (final s in chart)
        for (final item in s.items)
          if (item is MusicCollection &&
              item.kind == MusicCollectionKind.playlist)
            item,
      for (final s in chart)
        for (final item in s.items)
          if (item is MusicCollection &&
              item.kind == MusicCollectionKind.artist)
            item,
    ].take(16).toList();
    if (items.isEmpty) continue;
    shelves.add(MusicShelf(
        tr('Top in {country}',
            {'country': MusicTaste.countryName(countries[i])}),
        items));
  }
  final songs = <MusicTrack>[];
  final seen = <String>{};
  for (var round = 0; songs.length < 40; round++) {
    var any = false;
    for (final list in songLists) {
      if (round >= list.length) continue;
      any = true;
      if (seen.add(list[round].videoId)) songs.add(list[round]);
    }
    if (!any) break;
  }
  return TasteHome(stations: stationList, shelves: shelves, songs: songs);
}

/// How many different songs were played in the last 60 days.
int distinctRecent(List<MusicPlay> plays, DateTime now) => {
      for (final p in plays)
        if (now.difference(p.at) < const Duration(days: 60)) p.track.videoId
    }.length;

/// The songs played most in the last 30 days (recent plays count more).
List<MusicTrack> listenAgain(List<MusicPlay> plays, DateTime now,
    {int count = 12}) {
  final recent = [
    for (final p in plays)
      if (now.difference(p.at) < const Duration(days: 30)) p
  ];
  final weights = recentWeights(recent, now);
  final songs = {for (final p in recent) p.track.videoId: p.track};
  final ids = weights.keys.toList()
    ..sort((a, b) => weights[b]!.compareTo(weights[a]!));
  return [for (final id in ids.take(count)) songs[id]!];
}

/// Played 3 times or more, not in the last 3 weeks: most played first.
List<MusicTrack> forgottenFavourites(List<MusicPlay> plays, DateTime now,
    {int count = 12}) {
  final counts = <String, int>{};
  final last = <String, DateTime>{};
  final songs = <String, MusicTrack>{};
  for (final p in plays) {
    final id = p.track.videoId;
    counts[id] = (counts[id] ?? 0) + 1;
    songs[id] = p.track;
    final seen = last[id];
    if (seen == null || p.at.isAfter(seen)) last[id] = p.at;
  }
  final ids = [
    for (final id in counts.keys)
      if (counts[id]! >= 3 &&
          now.difference(last[id]!) > const Duration(days: 21))
        id
  ]..sort((a, b) => counts[b]!.compareTo(counts[a]!));
  return [for (final id in ids.take(count)) songs[id]!];
}

/// The artists played most lately (with their page), each with the song of
/// theirs played most: a station.
List<MusicStation> stations(List<MusicPlay> plays, DateTime now,
    {int count = 8}) {
  final weight = <String, double>{};
  final artist = <String, MusicArtistRef>{};
  final songPlays = <String, Map<String, int>>{};
  final songs = <String, MusicTrack>{};
  final playsOf = <String, int>{};
  for (final p in plays) {
    final age =
        now.difference(p.at).inMinutes / const Duration(days: 30).inMinutes;
    final w = math.pow(0.5, math.max(0, age)).toDouble();
    for (final a in p.track.artists) {
      final id = a.id;
      if (id == null) continue;
      weight[id] = (weight[id] ?? 0) + w;
      artist[id] = a;
      playsOf[id] = (playsOf[id] ?? 0) + 1;
      final bySong = songPlays.putIfAbsent(id, () => {});
      bySong[p.track.videoId] = (bySong[p.track.videoId] ?? 0) + 1;
      songs[p.track.videoId] = p.track;
    }
  }
  final ids = weight.keys.toList()
    ..sort((a, b) => weight[b]!.compareTo(weight[a]!));
  return [
    for (final id in ids.take(count))
      (
        artist: artist[id]!,
        seed: songs[(songPlays[id]!.entries.toList()
              ..sort((a, b) => b.value.compareTo(a.value)))
            .first
            .key]!,
        plays: playsOf[id]!,
      )
  ];
}
