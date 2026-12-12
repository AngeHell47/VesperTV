// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';

import '../../utils/app_store.dart';
import '../youtube_streams.dart';
import 'music_models.dart';
import 'music_player.dart';
import 'music_server_catalog.dart';
import 'ytm_client.dart';

/// The music service didn't answer (no connection, an error page): the
/// screen says so and offers Retry, unlike an empty answer ("nothing
/// found").
class MusicUnavailable implements Exception {
  const MusicUnavailable(this.why);

  final String why;

  @override
  String toString() => 'MusicUnavailable($why)';
}

/// What V-Musik's screens and player ask of its music: pages, searches,
/// radios, lyrics and the signed-in account's library and likes.
///
/// Android and computers ask YouTube Music themselves ([YtmClient]). Apple
/// builds ask a V-Musik server instead: a box or computer at home running
/// VesperTV with V-Musik settings > V-Musik server on, added in Media Hub
/// as a Jellyfin server ([ServerMusicCatalog]; owner, 2026-12-06: "use this
/// box as a V-Musik server ... They log that login into media hub").
/// dev-notes/vmusik-server.md.
abstract class MusicCatalog {
  /// The music in use: the V-Musik server on Apple ([kAppStoreBinary]
  /// first, so the compiler leaves the YouTube Music client out of an App
  /// Store binary: tools/appstore/check_binary.py), YouTube Music elsewhere.
  /// [MusicCatalog.none] while Apple has no server.
  static MusicCatalog get current {
    if (kAppStoreBinary || !MusicPlayer.supported) {
      return ServerMusicCatalog.active ?? none;
    }
    return debugOverride ?? YtmClient.instance;
  }

  /// Tests: the music [current] answers with (not on Apple).
  static MusicCatalog? debugOverride;

  /// V-Musik can play: YouTube Music (Android, computers), or Apple with a
  /// V-Musik server in Media Hub.
  static bool get available =>
      MusicPlayer.supported || ServerMusicCatalog.active != null;

  /// No music to ask: every call answers [MusicUnavailable].
  static const MusicCatalog none = _NoMusic();

  /// Requests go as a signed-in account (its Home, library, likes).
  bool get signedIn;

  /// Everything found: top result, songs, albums, artists...
  Future<MusicSearchResults> search(String query);

  /// One of a search's filter chips ([MusicSearchResults.filters]).
  Future<MusicSearchResults> searchFiltered(String query, String params);

  /// Songs only (the Songs chip): more of them than [search] gives.
  Future<List<MusicTrack>> searchSongs(String query);

  /// Words completing [input] and a few quick results.
  Future<({List<String> words, List<Object> items})> suggestions(String input);

  /// The start page: new and popular music, or the account's own.
  Future<List<MusicShelf>> home();

  /// The charts where the device is, or of [country] (a two-letter code from
  /// `MusicTaste.chartCountries`; Personalize's countries).
  Future<List<MusicShelf>> charts({String? country});

  Future<List<MusicShelf>> newReleases();

  Future<List<MusicCollection>> moods();

  /// An album, playlist, artist or mood page.
  Future<MusicPage> page(String id, {String? params});

  /// The next songs of a long playlist ([MusicPage.continuation]).
  Future<({List<MusicTrack> tracks, String? continuation})> more(
      String continuation,
      {MusicPage? page});

  /// Songs that go with [videoId] (a radio / "Up next"), or a playlist's
  /// radio ([playlistId], an artist's Mix).
  Future<MusicRadio> radio(String videoId,
      {String? playlistId, String? params});

  /// The radio's next songs ([MusicRadio.continuation]).
  Future<MusicRadio> radioMore(String continuation, {String? playlistId});

  /// A song's lyrics (plain text), when there are some.
  Future<({String text, String? source})?> lyrics(String videoId);

  /// One of the signed-in account's library lists (playlists, albums,
  /// artists): the first page and up to [pages] more.
  Future<List<Object>> library(String browseId, {int pages = 3});

  /// Likes (or un-likes) [videoId] on the signed-in account.
  Future<void> rate(String videoId, {required bool like});

  /// A new private playlist on the signed-in account: its id.
  Future<String?> createPlaylist(String title, List<String> videoIds,
      {String description = ''});

  /// Adds songs at the end of the account's playlist [playlistId].
  Future<void> addToPlaylist(String playlistId, List<String> videoIds);

  /// A counted play on the signed-in account (its own picks learn).
  Future<void> addToHistory(String videoId);
}

/// What V-Musik's players open for a song: the box's copy of it on Apple
/// ([ServerMusicCatalog.audio]), YouTube's own elsewhere. The engines'
/// default (`MusicResolver`).
Future<MusicAudioStream?> resolveMusicAudio(String videoId) {
  if (kAppStoreBinary || !MusicPlayer.supported) {
    return ServerMusicCatalog.active?.audio(videoId) ?? Future.value();
  }
  return YouTubeStreams.instance.resolveAudio(videoId);
}

/// A song whose address stopped working (its links ran out, a piece
/// failed): the next [resolveMusicAudio] asks again.
void forgetMusicAudio(String videoId) {
  if (kAppStoreBinary || !MusicPlayer.supported) {
    ServerMusicCatalog.active?.forgetAudio(videoId);
    return;
  }
  YouTubeStreams.instance.forgetAudio(videoId);
}

class _NoMusic implements MusicCatalog {
  const _NoMusic();

  static Never _none() => throw const MusicUnavailable('no music server');

  @override
  bool get signedIn => false;

  @override
  Future<MusicSearchResults> search(String query) async => _none();

  @override
  Future<MusicSearchResults> searchFiltered(
          String query, String params) async =>
      _none();

  @override
  Future<List<MusicTrack>> searchSongs(String query) async => _none();

  @override
  Future<({List<String> words, List<Object> items})> suggestions(
          String input) async =>
      _none();

  @override
  Future<List<MusicShelf>> home() async => _none();

  @override
  Future<List<MusicShelf>> charts({String? country}) async => _none();

  @override
  Future<List<MusicShelf>> newReleases() async => _none();

  @override
  Future<List<MusicCollection>> moods() async => _none();

  @override
  Future<MusicPage> page(String id, {String? params}) async => _none();

  @override
  Future<({List<MusicTrack> tracks, String? continuation})> more(
          String continuation,
          {MusicPage? page}) async =>
      _none();

  @override
  Future<MusicRadio> radio(String videoId,
          {String? playlistId, String? params}) async =>
      _none();

  @override
  Future<MusicRadio> radioMore(String continuation,
          {String? playlistId}) async =>
      _none();

  @override
  Future<({String text, String? source})?> lyrics(String videoId) async => null;

  @override
  Future<List<Object>> library(String browseId, {int pages = 3}) async =>
      const [];

  @override
  Future<void> rate(String videoId, {required bool like}) async {}

  @override
  Future<String?> createPlaylist(String title, List<String> videoIds,
          {String description = ''}) async =>
      null;

  @override
  Future<void> addToPlaylist(String playlistId, List<String> videoIds) async {}

  @override
  Future<void> addToHistory(String videoId) async {}
}
