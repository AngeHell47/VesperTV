// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../l10n/l10n.dart';
import '../../utils/app_store.dart';
import 'music_catalog.dart';
import 'music_models.dart';
import 'music_search_filter.dart';
import 'ytm_account.dart';
import 'ytm_parser.dart';

export 'music_catalog.dart' show MusicUnavailable;

/// What [YtmClient._decode] read of an answer: plain data, so it can come
/// from an isolate.
typedef _Answer<T> = ({
  T? value,
  MusicUnavailable? unavailable,
  String? unreadable,
  bool? loggedIn,
  String? visitor,
});

/// V-Musik's catalogue: YouTube Music's own web client (InnerTube,
/// WEB_REMIX): search, pages, radios, charts, moods, lyrics. The songs
/// themselves come from [YouTubeStreams.resolveAudio].
///
/// Signed out (no account, no key), like YouTube Music's own site before
/// signing in, unless this profile linked its YouTube Music account in
/// V-Musik settings ([YtmAccounts]): then every request goes as that account
/// (its Home, library, likes and history), as music.youtube.com's own do.
/// Answers in the app's language ([L10n.code]) for the device's country.
class YtmClient implements MusicCatalog {
  YtmClient({
    http.Client? client,
    String Function()? language,
    String Function()? country,
    YtmSignIn? Function()? signIn,
    void Function(YtmSignIn signIn, Map<String, String> fresh)? renewed,
    void Function(YtmSignIn signIn)? expired,
    DateTime Function()? now,
    bool Function()? kids,
  })  : _client = client ?? http.Client(),
        _language = language ?? (() => L10n.code),
        _country = country ??
            (() => PlatformDispatcher.instance.locale.countryCode ?? 'US'),
        _signIn = signIn ?? (() => YtmAccounts.instance.active),
        _renewed = renewed ?? YtmAccounts.instance.renewed,
        _expired = expired ??
            ((signIn) => unawaited(YtmAccounts.instance.markExpired(signIn))),
        _now = now ?? DateTime.now,
        _kids = kids ?? (() => kidsProfile());

  static final instance = YtmClient();

  /// Whether the profile in use is a kids profile: set by the app root.
  /// Every request then asks for YouTube's Restricted Mode
  /// (`enableSafetyMode`, as YouTube's own clients send it), and no music
  /// video is listed anywhere ([MusicKids]; owner, 2026-12-05).
  static bool Function() kidsProfile = () => false;

  final http.Client _client;
  final String Function() _language;
  final String Function() _country;
  final YtmSignIn? Function() _signIn;
  final void Function(YtmSignIn signIn, Map<String, String> fresh) _renewed;
  final void Function(YtmSignIn signIn) _expired;
  final DateTime Function() _now;
  final bool Function() _kids;

  static const _version = '1.20251201.01.00';
  static const _agent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
      'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/133.0.0.0 Safari/537.36';

  /// The Songs filter of a search (YouTube Music's own chip).
  static const songsFilter = 'EgWKAQIIAWoQEAMQBBAJEAoQBRAREBAQFQ==';

  /// YouTube Music's anonymous visitor id from its first answer: later
  /// signed-out calls send it back, as its site does, so pages stay
  /// consistent. A signed-in call's cookies carry the account's own.
  String? _visitor;

  /// Whether requests go as a signed-in YouTube Music account now.
  @override
  bool get signedIn => _signIn() != null;

  /// An answer this big is read (JSON and parser) on an isolate of its own:
  /// a genre page is 350 KB and over, and reading it held the UI while the
  /// viewer typed on Personalize. Smaller ones aren't worth the isolate.
  @visibleForTesting
  static int isolateBytes = 64 * 1024;

  /// Tests: answers read on an isolate so far.
  @visibleForTesting
  static int debugIsolateReads = 0;

  static Object? _raw(Object? json) => json;

  /// [bytes] read and parsed. Static, and [parse] must hold nothing of the
  /// client: both go to the isolate ([_pageOf], [_moreOf]).
  static _Answer<T> _decode<T>(
      Uint8List bytes, T Function(Object? json) parse) {
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      throw const MusicUnavailable('not JSON');
    }
    final context = json is Map ? json['responseContext'] : null;
    final visitor = context is Map ? context['visitorData'] : null;
    bool? loggedIn;
    try {
      loggedIn = loggedInOf(json);
    } catch (_) {
      // Doesn't say.
    }
    T? value;
    MusicUnavailable? unavailable;
    String? unreadable;
    try {
      value = parse(json);
    } on MusicUnavailable catch (e) {
      unavailable = e;
    } catch (e) {
      unreadable = '$e';
    }
    return (
      value: value,
      unavailable: unavailable,
      unreadable: unreadable,
      loggedIn: loggedIn,
      visitor: visitor is String && visitor.isNotEmpty ? visitor : null,
    );
  }

  static Future<_Answer<T>> _decodeAside<T>(
      Uint8List bytes, T Function(Object? json) parse) async {
    if (bytes.length < isolateBytes) return _decode(bytes, parse);
    try {
      final answer = await Isolate.run(() => _decode(bytes, parse));
      debugIsolateReads++;
      return answer;
    } on MusicUnavailable {
      rethrow;
    } catch (e) {
      debugPrint('Music: read on the main isolate (${e.runtimeType})');
      return _decode(bytes, parse);
    }
  }

  /// One request, its answer as it came ([_ask]).
  Future<Object?> _call(String endpoint, Map<String, Object?> body,
          {bool needsAccount = false}) =>
      _ask(endpoint, body, _raw, needsAccount: needsAccount);

  /// One request, read by [parse]. [as]: a sign-in to try before it is kept
  /// (V-Musik settings checking it); [needsAccount]: only a signed-in answer makes sense (the
  /// library, likes, history); [signedOut]: as nobody.
  Future<T> _ask<T>(String endpoint, Map<String, Object?> body,
      T Function(Object? json) parse,
      {Map<String, String>? query,
      YtmSignIn? as,
      bool needsAccount = false,
      bool signedOut = false}) async {
    // App Store builds: V-Musik is left out, and so is YouTube Music's API
    // (tools/appstore/check_binary.py).
    if (kAppStoreBinary) throw const MusicUnavailable('App Store build');
    final account = signedOut ? null : (as ?? _signIn());
    if (needsAccount && account == null) {
      throw const MusicUnavailable('signed out');
    }
    final country = _country().toUpperCase();
    final http.Response response;
    try {
      response = await _client
          .post(
            Uri.https('music.youtube.com', '/youtubei/v1/$endpoint',
                {'prettyPrint': 'false', ...?query}),
            headers: {
              'content-type': 'application/json',
              'origin': YtmSignIn.musicOrigin,
              'referer': 'https://music.youtube.com/',
              'user-agent': _agent,
              'x-youtube-client-name': '67',
              'x-youtube-client-version': _version,
              if (account == null && _visitor != null)
                'x-goog-visitor-id': _visitor!,
              if (account != null) ..._accountHeaders(account),
            },
            body: jsonEncode({
              'context': {
                'client': {
                  'clientName': 'WEB_REMIX',
                  'clientVersion': _version,
                  'hl': _language(),
                  'gl':
                      RegExp(r'^[A-Z]{2}$').hasMatch(country) ? country : 'US',
                  if (account == null && _visitor != null)
                    'visitorData': _visitor,
                },
                if (_kids()) 'user': {'enableSafetyMode': true},
              },
              ...body,
            }),
          )
          .timeout(const Duration(seconds: 12));
    } on TimeoutException {
      throw const MusicUnavailable('no answer');
    } catch (e) {
      throw MusicUnavailable('${e.runtimeType}');
    }
    if (account != null && as == null) {
      _renewed(account, YtmSignIn.setCookies(response.headers['set-cookie']));
    }
    if (response.statusCode == 401 && account != null) {
      // The sign-in itself was refused: V-Musik is signed out from now on
      // (V-Musik settings ask to sign in again); a page still shows,
      // signed out.
      debugPrint('Music: $endpoint refused the sign-in');
      if (as != null) throw const MusicUnavailable('signed out');
      _expired(account);
      if (needsAccount) throw const MusicUnavailable('signed out');
      return _ask(endpoint, body, parse, query: query, signedOut: true);
    }
    if (response.statusCode != 200) {
      debugPrint('Music: $endpoint HTTP ${response.statusCode}');
      throw MusicUnavailable('HTTP ${response.statusCode}');
    }
    final answer = await _decodeAside(response.bodyBytes, parse);
    if (account != null && as == null && answer.loggedIn == false) {
      // Google ended the sign-in (signed out elsewhere, a password change):
      // the answer is a signed-out one.
      _expired(account);
      if (needsAccount) throw const MusicUnavailable('signed out');
    }
    if (account == null) _visitor ??= answer.visitor;
    if (answer.unavailable case final e?) throw e;
    if (answer.unreadable case final e?) {
      debugPrint('Music: $endpoint answer unreadable: $e');
      throw const MusicUnavailable('unreadable');
    }
    return answer.value as T;
  }

  /// The signed-in headers music.youtube.com sends: the cookies and the
  /// SAPISIDHASH made from them ([YtmSignIn.authorization]).
  Map<String, String> _accountHeaders(YtmSignIn account) => {
        'cookie': account.cookieHeader,
        if (account.authorization(_now()) case final auth?)
          'authorization': auth,
        'x-goog-authuser': '0',
        'x-origin': YtmSignIn.musicOrigin,
      };

  /// [_ask] for a list or a page. The parsers leave out an item they can't
  /// read, but a field that changed type still throws (a cast's TypeError): that
  /// is "YouTube Music didn't answer" too, so every caller's
  /// `on MusicUnavailable` shows Retry instead of a spinner for good (alpha
  /// 1195 review).
  Future<T> _read<T>(String endpoint, Map<String, Object?> body,
          T Function(Object? json) parse,
          {YtmSignIn? as, bool needsAccount = false}) =>
      _ask(endpoint, body, parse, as: as, needsAccount: needsAccount);

  static MusicPage Function(Object? json) _pageOf(String id) =>
      (json) => parsePage(json, id);

  static ({List<MusicTrack> tracks, String? continuation}) Function(
      Object? json) _moreOf(
          MusicPage? page) =>
      (json) => parseMore(json, page: page);

  static List<MusicTrack> _songsOf(Object? json) => parseSearch(json).songs;

  /// Everything YouTube Music finds: top result, songs, albums, artists...
  @override
  Future<MusicSearchResults> search(String query) =>
      _read('search', {'query': query}, parseSearch).then(_forKids);

  /// One of a search's filter chips ([MusicSearchResults.filters]).
  @override
  Future<MusicSearchResults> searchFiltered(String query, String params) =>
      _read('search', {'query': query, 'params': params}, parseSearch)
          .then(_forKids);

  /// Songs only (the Songs chip): more of them than [search] gives.
  @override
  Future<List<MusicTrack>> searchSongs(String query) =>
      _read('search', {'query': query, 'params': songsFilter}, _songsOf);

  /// Words completing [input] and a few quick results.
  @override
  Future<({List<String> words, List<Object> items})> suggestions(
          String input) =>
      _read('music/get_search_suggestions', {'input': input}, parseSuggestions)
          .then((s) =>
              _kids() ? (words: s.words, items: MusicKids.items(s.items)) : s);

  /// YouTube Music's own start page: new and popular music signed out, the
  /// account's Quick picks, Listen again and mixes signed in.
  @override
  Future<List<MusicShelf>> home() =>
      _read('browse', {'browseId': 'FEmusic_home'}, parseShelves)
          .then(_shelvesForKids);

  /// YouTube Music's Charts page, signed out: its video charts and top
  /// artists. A [country] is the page's own country menu
  /// (`formData.selectedValues`, as its site sends it); a code the menu
  /// doesn't list answers the page's own choice.
  @override
  Future<List<MusicShelf>> charts({String? country}) => _read(
          'browse',
          {
            'browseId': 'FEmusic_charts',
            if (country != null && RegExp(r'^[A-Z]{2}$').hasMatch(country))
              'formData': {
                'selectedValues': [country]
              },
          },
          parseShelves)
      .then(_shelvesForKids);

  @override
  Future<List<MusicShelf>> newReleases() =>
      _read('browse', {'browseId': 'FEmusic_new_releases'}, parseShelves)
          .then(_shelvesForKids);

  @override
  Future<List<MusicCollection>> moods() =>
      _read('browse', {'browseId': 'FEmusic_moods_and_genres'}, parseMoods);

  /// An album, playlist, artist or mood page.
  @override
  Future<MusicPage> page(String id, {String? params}) => _read(
          'browse',
          {
            'browseId': id,
            if (params != null) 'params': params,
          },
          _pageOf(id))
      .then((p) => _kids() ? MusicKids.page(p) : p);

  MusicSearchResults _forKids(MusicSearchResults r) =>
      _kids() ? MusicKids.search(r) : r;

  List<MusicShelf> _shelvesForKids(List<MusicShelf> s) =>
      _kids() ? MusicKids.shelves(s) : s;

  /// The next songs of a long playlist ([MusicPage.continuation]).
  @override
  Future<({List<MusicTrack> tracks, String? continuation})> more(
          String continuation,
          {MusicPage? page}) =>
      _read('browse', {'continuation': continuation}, _moreOf(page));

  /// Songs that go with [videoId] (YouTube Music's radio / "Up next"), or a
  /// playlist's radio ([playlistId], an artist's Mix).
  @override
  Future<MusicRadio> radio(String videoId,
          {String? playlistId, String? params}) =>
      _read(
          'next',
          {
            'videoId': videoId,
            'playlistId': playlistId ?? 'RDAMVM$videoId',
            if (params != null) 'params': params,
            'isAudioOnly': true,
            'enablePersistentPlaylistPanel': true,
            'tunerSettingValue': 'AUTOMIX_SETTING_NORMAL',
          },
          parseRadio);

  /// The radio's next songs ([MusicRadio.continuation]).
  @override
  Future<MusicRadio> radioMore(String continuation, {String? playlistId}) =>
      _read(
          'next',
          {
            'continuation': continuation,
            if (playlistId != null) 'playlistId': playlistId,
            'isAudioOnly': true,
            'enablePersistentPlaylistPanel': true,
          },
          parseRadio);

  /// YouTube Music's own lyrics of a song (plain text), when it has them.
  @override
  Future<({String text, String? source})?> lyrics(String videoId) async {
    final id = await _read(
        'next',
        {
          'videoId': videoId,
          'isAudioOnly': true,
        },
        lyricsBrowseIdOf);
    if (id == null) return null;
    return _read('browse', {'browseId': id}, parseLyricsPage);
  }

  // --- Signed in ---------------------------------------------------------------

  /// The account [signIn] belongs to (its name and picture); null when
  /// YouTube Music answers it as signed out (a sign-in that didn't finish).
  Future<YtmAccountInfo?> accountInfo(YtmSignIn signIn) =>
      _read('account/account_menu', const {}, parseAccountMenu, as: signIn);

  /// One of the signed-in account's library lists
  /// (`FEmusic_liked_playlists`, `FEmusic_liked_albums`,
  /// `FEmusic_library_corpus_artists`): the first page and up to [pages]
  /// more.
  @override
  Future<List<Object>> library(String browseId, {int pages = 3}) async {
    var page = await _read('browse', {'browseId': browseId}, parseLibrary,
        needsAccount: true);
    final items = [...page.items];
    final seen = {for (final item in items) _keyOf(item)};
    var token = page.continuation;
    for (var i = 0; i < pages && token != null; i++) {
      page = await _read('browse', {'continuation': token}, parseLibrary,
          needsAccount: true);
      for (final item in page.items) {
        if (seen.add(_keyOf(item))) items.add(item);
      }
      if (page.continuation == token) break;
      token = page.continuation;
    }
    return items;
  }

  static String _keyOf(Object item) => switch (item) {
        MusicTrack t => 'v:${t.videoId}',
        MusicCollection c => 'c:${c.id}',
        _ => '$item',
      };

  /// Likes (or un-likes) [videoId] on the signed-in account, as YouTube
  /// Music's own heart does.
  @override
  Future<void> rate(String videoId, {required bool like}) => _call(
      like ? 'like/like' : 'like/removelike',
      {
        'target': {'videoId': videoId}
      },
      needsAccount: true);

  /// A new private playlist on the signed-in account holding [videoIds] (the
  /// Spotify library import, when the viewer asks): its id. YouTube Music
  /// takes the songs 100 at a time.
  @override
  Future<String?> createPlaylist(String title, List<String> videoIds,
      {String description = ''}) async {
    final first = videoIds.take(100).toList();
    final json = await _call(
        'playlist/create',
        {
          'title': title,
          'description': description,
          'privacyStatus': 'PRIVATE',
          if (first.isNotEmpty) 'videoIds': first,
        },
        needsAccount: true);
    final id = json is Map ? json['playlistId'] : null;
    if (id is! String || id.isEmpty) return null;
    for (var i = 100; i < videoIds.length; i += 100) {
      await addToPlaylist(
          id, videoIds.sublist(i, math.min(i + 100, videoIds.length)));
    }
    return id;
  }

  /// Adds songs at the end of the account's playlist [playlistId], each once.
  @override
  Future<void> addToPlaylist(String playlistId, List<String> videoIds) => _call(
      'browse/edit_playlist',
      {
        'playlistId': playlistId,
        'actions': [
          for (final id in videoIds)
            {
              'action': 'ACTION_ADD_VIDEO',
              'addedVideoId': id,
              'dedupeOption': 'DEDUPE_OPTION_SKIP',
            }
        ],
      },
      needsAccount: true);

  /// Puts [videoId] into the signed-in account's YouTube history (when the
  /// viewer leaves that on): the song's playback ping, as YouTube Music's own
  /// player sends it, so the account's own Quick picks learn from V-Musik.
  @override
  Future<void> addToHistory(String videoId) async {
    final account = _signIn();
    if (account == null || !account.history) return;
    final json =
        await _call('player', {'videoId': videoId}, needsAccount: true);
    final base = _playbackUrl(json);
    if (base == null) return;
    final url = Uri.parse(base.replaceFirst(
        'https://s.youtube.com/', 'https://music.youtube.com/'));
    final ping = url.replace(queryParameters: {
      ...url.queryParameters,
      'ver': '2',
      'c': 'WEB_REMIX',
      'cpn': _cpn(),
    });
    try {
      final response = await _client.get(ping, headers: {
        'origin': YtmSignIn.musicOrigin,
        'referer': 'https://music.youtube.com/',
        'user-agent': _agent,
        ..._accountHeaders(account),
      }).timeout(const Duration(seconds: 12));
      if (response.statusCode >= 300) {
        debugPrint('Music: history ping HTTP ${response.statusCode}');
      }
    } catch (e) {
      debugPrint('Music: history ping failed (${e.runtimeType})');
    }
  }

  static String? _playbackUrl(Object? json) {
    if (json is! Map) return null;
    final tracking = json['playbackTracking'];
    if (tracking is! Map) return null;
    final playback = tracking['videostatsPlaybackUrl'];
    if (playback is! Map) return null;
    final url = playback['baseUrl'];
    return url is String && url.startsWith('https://') ? url : null;
  }

  /// A client playback nonce: 16 of YouTube's 64 id characters.
  static String _cpn() {
    const chars =
        'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_';
    final random = math.Random();
    return String.fromCharCodes(
        [for (var i = 0; i < 16; i++) chars.codeUnitAt(random.nextInt(64))]);
  }
}
