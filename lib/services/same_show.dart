// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/channel.dart';
import '../models/epg_program.dart';
import '../utils/channel_name_matching.dart';
import '../utils/title_search.dart';
import 'channel_name_events.dart' show isFillerProgrammeTitle;
import 'epg_service.dart';
import 'playing_game.dart';
import 'playlist_manager.dart';
import 'programme_art.dart';
import 'real_4k_channels.dart';
import 'storage_service.dart';

/// One row of the live Sources drawer's Also on tab.
@immutable
class SameShowEntry {
  const SameShowEntry({
    required this.channel,
    required this.playlist,
    this.programme,
    this.sameEpisode = false,
    this.quality,
    this.real4k = false,
  });

  final Channel channel;

  /// The playlist's name, '' with a single playlist.
  final String playlist;

  /// What it shows now (its time left).
  final EpgProgram? programme;

  /// The same episode as the one playing (both name it).
  final bool sameEpisode;

  /// What it measured (`1080p · H.264`), when known.
  final String? quality;
  final bool real4k;
}

/// The tab's answer: every channel found, in order (the drawer shows
/// [SameShow.max] at a time, then a Load more row).
@immutable
class SameShowResult {
  const SameShowResult(this.entries, {this.game = false});

  static const none = SameShowResult([]);

  final List<SameShowEntry> entries;

  /// The channels of the game playing (Sports Trak's This game).
  final bool game;
}

/// A programme title made comparable: its show ([key], folded) and the
/// episode it names, if any. Null = the title never matches another
/// channel's ([sameShowParts]).
typedef SameShowTitle = ({String key, String? episode});

/// "Forensic Files", "(New) Forensic Files", "Forensic Files S2 E4",
/// "Forensic Files - The Magic Bullet" are the same show; fillers ("No
/// information", "To Be Announced", "Off Air"), generic listings ("Paid
/// Programming", "News", "Movie") and games never match (games go through
/// Sports Trak's matcher).
SameShowTitle? sameShowParts(String title) {
  if (isFillerProgrammeTitle(title)) return null;
  // The guide's own clean-up for programme pictures: "New:" / "Live -" /
  // "(New)" tags off, generic titles and games out.
  final cleaned = ProgrammeArt.lookupTitle(title);
  if (cleaned == null) return null;
  var t = cleaned;
  String? episode;
  // "S2 E4", "S02E04", "S2 Ep 4", "Season 2 Episode 4".
  final se = RegExp(
          r'\s*[\(\[]?\s*(?:s(?:eason)?\s*(\d{1,3})\s*[,.\-]?\s*e(?:p(?:isode)?)?\.?\s*(\d{1,4}))\s*[\)\]]?',
          caseSensitive: false)
      .firstMatch(t);
  if (se != null) {
    episode = 's${int.parse(se.group(1)!)}e${int.parse(se.group(2)!)}';
    t = t.substring(0, se.start) + t.substring(se.end);
  } else {
    final ep = RegExp(r'\s*[\(\[]?\s*\b(?:episode|ep\.?)\s*(\d{1,4})\b[\)\]]?',
            caseSensitive: false)
        .firstMatch(t);
    if (ep != null) {
      episode = 'e${int.parse(ep.group(1)!)}';
      t = t.substring(0, ep.start) + t.substring(ep.end);
    }
  }
  // " - Episode title" (a spaced dash; "Spider-Man" keeps its own).
  final dash = RegExp(r'\s+[\-–—|]\s+').firstMatch(t);
  if (dash != null && dash.start > 0) {
    final rest = TitleSearch.fold(t.substring(dash.end));
    if (rest.isNotEmpty) episode ??= 't:$rest';
    t = t.substring(0, dash.start);
  }
  t = t.replaceAll(RegExp(r'[\s:,\-–—|]+$'), '').trim();
  final key = TitleSearch.fold(t);
  if (key.length < 2) return null;
  // What's left may be a generic word alone ("News - Morning").
  if (ProgrammeArt.lookupTitle(t) == null) return null;
  return (key: key, episode: episode);
}

/// Stream sources > Also on (owner, 2026-12-12; first called Same show, with another app's sheet:
/// "show matching programs sources. Now we only match channels for channel.
/// Having the options to see which channels plays the same program"): the
/// other live channels showing what the playing one shows now.
///
/// A game (Sports Trak knows it: [PlayingGame]) = the game's channels, as
/// the side panel's This game lists them. Else the programme on now: the
/// guide's programme search ([EpgService.searchProgrammes]) for its title,
/// the airings on now with the same show ([sameShowParts]), on the
/// viewer's channels as Search's Programmes row finds them
/// (`visibleChannels('tv')` by `normalizeEpgId(epgId)`: hidden, locked,
/// kids-not-allowed and viewer-off playlists already left out). Never the
/// channel itself or its copies (they are in Sources); one row per channel
/// (its copies are its own Sources).
class SameShow {
  SameShow._();

  /// Rows the drawer shows at a time (then a Load more row, like Search's).
  static const max = 60;

  /// The guide channel id -> the viewer's channels showing it, made once per
  /// channel list (the list is kept until the playlists change), in slices
  /// of [_slice] channels with a frame between them: 60k channels never
  /// hold the remote (handing them to an isolate copies them all, which
  /// costs more than the work).
  static final _byEpg = Expando<Future<Map<String, List<Channel>>>>();
  static const _slice = 4000;

  @visibleForTesting
  static Future<Map<String, List<Channel>>> indexOf(List<Channel> channels) =>
      _byEpg[channels] ??= () async {
        final map = <String, List<Channel>>{};
        for (var i = 0; i < channels.length; i++) {
          final c = channels[i];
          (map[normalizeEpgId(c.epgId)] ??= []).add(c);
          if (i % _slice == _slice - 1) {
            await Future<void>.delayed(Duration.zero);
          }
        }
        return map;
      }();

  /// Looked up when the tab opens (never on a zap).
  static Future<SameShowResult> find(
    Channel playing, {
    required PlaylistManager playlist,
    required EpgService epg,
    StorageService? storage,
    DateTime? now,
  }) async {
    final at = now ?? DateTime.now();
    final copyKey = channelCopyKey(playing.name);
    bool excluded(Channel c) =>
        c.id == playing.id ||
        channelCopyKey(c.name) == copyKey ||
        normalizeEpgId(c.epgId) == normalizeEpgId(playing.epgId);
    final multi = playlist.profiles.where((p) => p.enabled).length > 1;
    String playlistOf(Channel c) =>
        multi ? playlist.playlistNameFor(c.playlistId).trim() : '';

    // A game: Sports Trak's channels for it.
    if (storage != null && !storage.getSportsOff()) {
      try {
        await PlayingGame.check(playing,
            storage: storage, playlist: playlist, epg: epg);
      } catch (_) {}
      final game = PlayingGame.on(playing.id);
      if (game != null) {
        final seen = <String>{};
        final rows = <SameShowEntry>[
          for (final m in game.sources)
            if (!excluded(m.channel) &&
                seen.add(channelCopyKey(m.channel.name)))
              _entry(m.channel, playlist, epg, playlistOf),
        ];
        return SameShowResult(rows, game: true);
      }
    }

    final current = epg.getCurrentProgram(playing.epgId);
    final parts = current == null ? null : sameShowParts(current.title);
    if (current == null || parts == null) return SameShowResult.none;
    final watch = Stopwatch()..start();
    // The show's own words (tags and episode left out): every word must be
    // in a title the search keeps.
    final airings = await epg.searchProgrammes(parts.key,
        ahead: const Duration(minutes: 1), maxTitles: 60, limit: 3000);
    await playlist.ensureLiveChannelsLoaded();
    final index = await indexOf(playlist.visibleChannels(category: 'tv'));
    final seen = <String>{};
    final rows = <SameShowEntry>[];
    for (final p in airings) {
      if (!p.isNowPlaying(at)) continue;
      final other = sameShowParts(p.title);
      if (other == null || other.key != parts.key) continue;
      for (final c in index[normalizeEpgId(p.channelId)] ?? const <Channel>[]) {
        if (excluded(c) || !seen.add(channelCopyKey(c.name))) continue;
        rows.add(_entry(c, playlist, epg, playlistOf,
            programme: p,
            sameEpisode:
                parts.episode != null && parts.episode == other.episode));
      }
    }
    rows.sort((a, b) {
      if (a.sameEpisode != b.sameEpisode) return a.sameEpisode ? -1 : 1;
      return a.channel.name
          .toLowerCase()
          .compareTo(b.channel.name.toLowerCase());
    });
    debugPrint('SameShow: "${parts.key}" ${airings.length} airings, '
        '${rows.length} channels in ${watch.elapsedMilliseconds} ms');
    return SameShowResult(rows);
  }

  static SameShowEntry _entry(Channel c, PlaylistManager playlist,
          EpgService epg, String Function(Channel) playlistOf,
          {EpgProgram? programme, bool sameEpisode = false}) =>
      SameShowEntry(
        channel: c,
        playlist: playlistOf(c),
        programme: programme ?? epg.getCurrentProgram(c.epgId),
        sameEpisode: sameEpisode,
        quality: playlist.measuredOf(c)?.label,
        real4k: Real4kChannels.contains(c.id),
      );
}
