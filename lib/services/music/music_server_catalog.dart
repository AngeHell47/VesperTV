// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../youtube_streams.dart' show MusicAudioStream;
import 'music_catalog.dart';
import 'music_library.dart';
import 'music_models.dart';
import 'music_player.dart';
import 'music_proof.dart';
import 'music_wire.dart';

/// V-Musik's music from a V-Musik server: a box or computer at home with
/// V-Musik settings > V-Musik server on, added in Media Hub as a Jellyfin
/// server (owner, 2026-12-06: "They log that login into media hub jellyfin
/// server and media hub shows a new media tab for music"). Apple builds'
/// only music ([MusicCatalog.current]); dev-notes/vmusik-server.md.
///
/// Asks the box's `/VesperMusic/v1/` calls with the Jellyfin token Media Hub
/// signed in with; songs play from the box's own copy
/// (`/Audio/<id>/main.m3u8`, [audio]), since the music's links only answer
/// the address that asked for them.
class ServerMusicCatalog implements MusicCatalog {
  ServerMusicCatalog({
    required String base,
    required this.token,
    List<String> others = const [],
    this.onAddresses,
    this.serverId,
    this.proves = false,
    this.onIdentity,
    this.name = '',
    String deviceId = 'vespertv',
    http.Client? client,
    DateTime Function()? now,
  })  : primary = _trim(base),
        _deviceId = deviceId,
        _client = client ?? _newClient(),
        _now = now ?? DateTime.now {
    _bases.add(primary);
    _addOthers(others);
  }

  static String _trim(String base) {
    final b = base.trim();
    return b.endsWith('/') ? b.substring(0, b.length - 1) : b;
  }

  /// A box that isn't there (its home address away from home) is given up
  /// on after [_connectTimeout], not the whole request's [_timeout]: the
  /// next address gets its turn sooner.
  static http.Client _newClient() =>
      IOClient(HttpClient()..connectionTimeout = _connectTimeout);

  static const _connectTimeout = Duration(seconds: 6);

  /// An address typed in Media Hub (Second address) as the catalog keeps
  /// it: `http://` when it has no scheme, the source's own port ([like])
  /// when it names none. Null when it isn't an address.
  static String? normalizeAddress(String typed, {required String like}) {
    var text = typed.trim();
    if (text.isEmpty) return null;
    if (!text.contains('://')) text = 'http://$text';
    final uri = Uri.tryParse(text);
    if (uri == null ||
        uri.host.isEmpty ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      return null;
    }
    final own = Uri.tryParse(like);
    final port =
        uri.hasPort ? uri.port : (own != null && own.hasPort ? own.port : null);
    return _trim(Uri(
            scheme: uri.scheme,
            host: uri.host,
            port: port,
            path: uri.path == '/' ? '' : uri.path)
        .toString());
  }

  /// The server Apple's V-Musik asks now (Media Hub's enabled V-Musik server
  /// for the profile in use), or null.
  static ServerMusicCatalog? get active => changes.value;

  /// [active], for the tab and screens that follow it.
  static final changes = ValueNotifier<ServerMusicCatalog?>(null);

  /// Makes [catalog] the one asked (null: none); the same server and token
  /// keep the one already in use (its kept song addresses).
  static void use(ServerMusicCatalog? catalog) {
    final now = changes.value;
    if (catalog != null &&
        now != null &&
        now.primary == catalog.primary &&
        now.token == catalog.token) {
      // Its addresses may have changed (Second address, the box's own).
      now._addOthers(catalog._bases.skip(1));
      now.onAddresses = catalog.onAddresses;
      now.onIdentity = catalog.onIdentity;
      now.serverId ??= catalog.serverId;
      now.proves = now.proves || catalog.proves;
      return;
    }
    changes.value = catalog;
    // Whether the box's profile is signed in (Home, Library, likes).
    if (catalog != null) unawaited(catalog.info());
  }

  /// The app root's wiring on Apple: a song liked in V-Musik is liked on
  /// the box's account too, a counted play goes into its history (the box's
  /// own History switch decides), when the box's profile is signed in.
  static void wireAccount() {
    MusicLibrary.onLiked = (track, liked) {
      final box = active;
      if (box == null || !box.signedIn) return;
      unawaited(box
          .rate(track.videoId, like: liked)
          .catchError((Object e) => debugPrint('MusicServer: like not sent')));
    };
    MusicPlayer.onPlayCounted = (song) {
      final box = active;
      if (box == null || !box.signedIn) return;
      unawaited(box.addToHistory(song.videoId));
    };
  }

  /// The server's address as Media Hub keeps it (`http://host:8097`).
  final String primary;

  /// The address asked now: [primary], or another of [addresses] after it
  /// stopped answering (owner, 2026-12-07: the home address away from home,
  /// the Tailscale one there).
  String get base => _bases[_at];

  /// [primary] first, then its other addresses
  /// ([MediaServerLogin.addresses]).
  final List<String> _bases = [];
  int _at = 0;

  List<String> get addresses => List.unmodifiable(_bases);

  /// Addresses the box named that the source didn't keep yet: the source
  /// keeps them ([ArchiveService.setMusicServerAddresses], main.dart).
  void Function(List<String> others)? onAddresses;

  /// The box's id ([MediaServerLogin.serverId]): another address is only
  /// used once it is this box ([_sameBox]).
  String? serverId;

  /// The box proves itself ([MusicProof]); once seen, an address that
  /// doesn't is never used ([MediaServerLogin.proves]).
  bool proves;

  /// The id / proof support learned from the box: kept with the source.
  void Function(String? serverId, bool proves)? onIdentity;

  final String token;

  /// The server's name ("V-Musik (Living room)").
  final String name;

  final String _deviceId;
  final http.Client _client;
  final DateTime Function() _now;

  /// What the server said last: its profile has a signed-in account.
  bool _signedIn = false;

  /// The box refused this sign-in (a New password there): V-Musik's screens
  /// say to add it again in Media Hub.
  bool signedOut = false;

  static const _timeout = Duration(seconds: 15);

  @override
  bool get signedIn => _signedIn;

  Map<String, String> get _headers => {
        'authorization': 'MediaBrowser Client="VesperTV", Device="VesperTV", '
            'DeviceId="$_deviceId", Version="1", Token="$token"',
        'x-emby-token': token,
        'accept': 'application/json',
      };

  Uri _uri(String path, [Map<String, String>? query, String? on]) {
    final uri = Uri.parse('${on ?? base}/VesperMusic/v1/$path');
    return query == null || query.isEmpty
        ? uri
        : uri.replace(queryParameters: query);
  }

  Object? _answer(http.Response response, String path) {
    final signed = response.headers['x-vesper-signed-in'];
    if (signed != null) _signedIn = signed == '1';
    if (response.statusCode == 200) {
      signedOut = false;
      try {
        return jsonDecode(utf8.decode(response.bodyBytes));
      } catch (_) {
        throw const MusicUnavailable('unreadable');
      }
    }
    debugPrint('MusicServer: $path HTTP ${response.statusCode}');
    if (response.statusCode == 401) {
      signedOut = true;
      throw const MusicUnavailable('signed out');
    }
    throw MusicUnavailable('HTTP ${response.statusCode}');
  }

  Future<Object?> _get(String path,
      [Map<String, String>? query, Duration timeout = _timeout]) async {
    final response = await _send(path,
        (on) => _client.get(_uri(path, query, on), headers: _headers), timeout);
    return _answer(response, path);
  }

  Future<Object?> _post(String path, Map<String, Object?> body) async {
    final response = await _send(
        path,
        (on) => _client.post(_uri(path, null, on),
            headers: {..._headers, 'content-type': 'application/json'},
            body: jsonEncode(body)),
        _timeout,
        post: true);
    return _answer(response, path);
  }

  /// No address answered: requests fail at once until then ([_send]), not
  /// after a connect timeout and a look at every address each time.
  DateTime? _noneUntil;
  static const _noneFor = Duration(seconds: 30);

  /// [request] on the address in use; no answer with another address known
  /// = the first other address that proves to be this box ([_sameBox])
  /// takes over and the request goes again there. A [post] (a like, a
  /// playlist) goes again only when it never reached the box (no
  /// connection): one whose answer was lost may have been done already.
  Future<http.Response> _send(String path,
      Future<http.Response> Function(String on) request, Duration timeout,
      {bool post = false}) async {
    final none = _noneUntil;
    if (none != null && none.isAfter(_now())) {
      throw const MusicUnavailable('no connection');
    }
    final tried = base;
    Object failure;
    try {
      final r = await request(tried).timeout(timeout);
      _noneUntil = null;
      return r;
    } catch (e) {
      failure = e;
    }
    final again = !post || _notConnected(failure);
    if (_bases.length > 1 && again) {
      if (await _moveFrom(tried)) {
        try {
          final r = await request(base).timeout(timeout);
          _noneUntil = null;
          return r;
        } catch (e) {
          failure = e;
        }
      } else {
        _noneUntil = _now().add(_noneFor);
      }
    }
    debugPrint('MusicServer: $path failed (${failure.runtimeType})');
    throw const MusicUnavailable('no connection');
  }

  /// No connection was made (nothing reached the box): the connect itself
  /// failed or timed out. A response that never came is a timeout, not this.
  static bool _notConnected(Object e) =>
      e is SocketException || e is http.ClientException || e is HttpException;

  /// How long another address gets to answer ([_moveFrom], [recheck]).
  static const _probeTimeout = Duration(seconds: 5);

  Future<bool>? _moving;

  /// [failed] gave no answer: the first other address that proves to be
  /// this box takes over (one look at a time; a request that failed on the
  /// old address after another already moved just goes again).
  Future<bool> _moveFrom(String failed) {
    if (base != failed) return Future.value(true);
    return _moving ??= () async {
      try {
        final found = await _firstSameBox([
          for (final b in _bases)
            if (b != failed) b
        ]);
        if (found == null) {
          debugPrint('MusicServer: no other address of ${_bases.length} '
              'is this box');
          return false;
        }
        _useAddress(found, 'the one in use gave no answer');
        return true;
      } finally {
        _moving = null;
      }
    }();
  }

  /// Back on screen (main.dart): the first address that proves to be this
  /// box now (the iPhone may have left the home Wi-Fi, or come back to it).
  Future<void> recheck() async {
    if (_bases.length < 2) return;
    final found = await _firstSameBox(_bases);
    if (found == null) return;
    _noneUntil = null;
    if (found != base) _useAddress(found, 'proved first');
  }

  /// The first of [bases] that proves to be this box ([_sameBox]), or null.
  Future<String?> _firstSameBox(List<String> bases) {
    if (bases.isEmpty) return Future.value();
    final done = Completer<String?>();
    var left = bases.length;
    for (final b in bases) {
      _sameBox(b).then<void>((same) {
        if (same && !done.isCompleted) done.complete(b);
      }, onError: (Object _) {}).whenComplete(() {
        if (--left == 0 && !done.isCompleted) done.complete(null);
      });
    }
    return done.future;
  }

  /// [b] is this box, asked without this sign-in's token (it never goes to
  /// an address before that address is proven): the box answers
  /// `/VesperMusic/v1/prove` with an HMAC keyed by the token
  /// ([MusicProof]). A box from before the proof (401 / 404 there, and none
  /// ever seen: [proves]) is taken by its public id, the one kept at
  /// sign-in, and only on a home network / Tailscale address.
  Future<bool> _sameBox(String b) async {
    final nonce = MusicProof.newNonce();
    final http.Response r;
    try {
      r = await _client
          .get(Uri.parse('$b/VesperMusic/v1/prove').replace(queryParameters: {
            'n': nonce,
            't': MusicProof.lookup(token, nonce),
          }))
          .timeout(_probeTimeout);
    } catch (_) {
      return false;
    }
    if (r.statusCode == 200) {
      Map json;
      try {
        json = _map(jsonDecode(utf8.decode(r.bodyBytes)));
      } catch (_) {
        return false;
      }
      final id = json['id'], proof = json['p'];
      if (id is! String || proof is! String) return false;
      final known = serverId;
      if (known != null && id != known) return false;
      final ok = MusicProof.same(proof, MusicProof.answer(token, nonce, id));
      if (!ok) {
        debugPrint('MusicServer: ${_kindOf(b)} address answered a wrong '
            'proof (not this box)');
      }
      return ok;
    }
    if ((r.statusCode == 401 || r.statusCode == 404) && !proves) {
      final known = serverId;
      if (known == null || !_homeOrTailscale(b)) {
        debugPrint('MusicServer: ${_kindOf(b)} address can\'t prove it is '
            'this box (an older box${known == null ? ', its id not known' : ''})');
        return false;
      }
      try {
        final pub = await _client
            .get(Uri.parse('$b/System/Info/Public'))
            .timeout(_probeTimeout);
        if (pub.statusCode != 200) return false;
        final json = _map(jsonDecode(utf8.decode(pub.bodyBytes)));
        return json['VesperMusic'] == 1 && json['Id'] == known;
      } catch (_) {
        return false;
      }
    }
    return false;
  }

  static bool _homeOrTailscale(String base) => _kindOf(base) != _otherKind;

  void _useAddress(String b, String why) {
    final i = _bases.indexOf(b);
    if (i < 0 || i == _at) return;
    _at = i;
    // Song links name the old address.
    _audio.clear();
    _audioMissUntil.clear();
    debugPrint('MusicServer: address ${i + 1} of ${_bases.length} '
        '(${_kindOf(b)}) now ($why)');
  }

  static const _otherKind = 'a name or another address';

  /// For the Send log (no address): Tailscale, home network or other.
  static String _kindOf(String base) {
    final host = Uri.tryParse(base)?.host ?? '';
    final parts = host.split('.').map(int.tryParse).toList();
    if (parts.length == 4 && parts.every((p) => p != null)) {
      final a = parts[0]!, b = parts[1]!;
      if (a == 100 && (b & 0xC0) == 64) return 'Tailscale';
      if (a == 10 ||
          (a == 172 && b >= 16 && b <= 31) ||
          (a == 192 && b == 168)) {
        return 'home network';
      }
    }
    return _otherKind;
  }

  void _addOthers(Iterable<String> others) {
    for (final o in others) {
      final b = _trim(o);
      if (b.isNotEmpty && !_bases.contains(b)) _bases.add(b);
    }
  }

  static Map _map(Object? json) => json is Map ? json : const {};

  /// The server's own description (version, signed in, kids profile), or
  /// null when it isn't a V-Musik server.
  Future<Map?> info() async {
    try {
      final json = await _get('info');
      if (json is! Map) return null;
      _learn(json['addrs']);
      await _learnIdentity(json);
      return json;
    } on MusicUnavailable {
      return null;
    }
  }

  /// The address in use answered this sign-in: it is the box. Its id (a
  /// source added before ids were kept) and that it proves itself
  /// (`info` v2) are kept ([onIdentity]).
  Future<void> _learnIdentity(Map info) async {
    final v = info['v'];
    final provesNow = v is int && v >= 2;
    var changed = false;
    if (provesNow && !proves) {
      proves = true;
      changed = true;
    }
    if (serverId == null) {
      try {
        final pub = await _client
            .get(Uri.parse('$base/System/Info/Public'))
            .timeout(_probeTimeout);
        final id = pub.statusCode == 200
            ? _map(jsonDecode(utf8.decode(pub.bodyBytes)))['Id']
            : null;
        if (id is String && id.isNotEmpty) {
          serverId = id;
          changed = true;
        }
      } catch (_) {}
    }
    if (changed) onIdentity?.call(serverId, proves);
  }

  /// The addresses the box answers on (its home network, Tailscale): the
  /// ones this sign-in didn't know are kept ([onAddresses]), so leaving
  /// the house needs nothing typed.
  void _learn(Object? addrs) {
    if (addrs is! List) return;
    final before = _bases.length;
    _addOthers([
      for (final a in addrs)
        if (a is String &&
            (a.startsWith('http://') || a.startsWith('https://')))
          a,
    ]);
    if (_bases.length == before) return;
    debugPrint('MusicServer: the box named ${_bases.length - before} more '
        'address(es) (${_bases.skip(before).map(_kindOf).join(', ')})');
    onAddresses?.call(_bases.skip(1).toList());
  }

  @override
  Future<MusicSearchResults> search(String query) async =>
      MusicWire.searchFrom(await _get('search', {'q': query}));

  @override
  Future<MusicSearchResults> searchFiltered(
          String query, String params) async =>
      MusicWire.searchFrom(
          await _get('search', {'q': query, 'params': params}));

  @override
  Future<List<MusicTrack>> searchSongs(String query) async =>
      MusicWire.tracksFrom(_map(await _get('songs', {'q': query}))['tr']);

  @override
  Future<({List<String> words, List<Object> items})> suggestions(
      String input) async {
    final json = _map(await _get('suggest', {'q': input}));
    return (
      words: [
        for (final w in (json['w'] is List ? json['w'] as List : const []))
          if (w is String) w,
      ],
      items: MusicWire.itemsFrom(json['items']),
    );
  }

  @override
  Future<List<MusicShelf>> home() async =>
      MusicWire.shelvesFrom(_map(await _get('home'))['sh']);

  @override
  Future<List<MusicShelf>> charts({String? country}) async =>
      MusicWire.shelvesFrom(_map(await _get(
          'charts', {if (country != null) 'c': country}))['sh']);

  @override
  Future<List<MusicShelf>> newReleases() async =>
      MusicWire.shelvesFrom(_map(await _get('new'))['sh']);

  @override
  Future<List<MusicCollection>> moods() async =>
      MusicWire.collectionsFrom(_map(await _get('moods'))['items']);

  @override
  Future<MusicPage> page(String id, {String? params}) async {
    final page = MusicWire.pageFrom(
        await _get('page', {'id': id, if (params != null) 'params': params}));
    if (page == null) throw const MusicUnavailable('unreadable');
    return page;
  }

  @override
  Future<({List<MusicTrack> tracks, String? continuation})> more(
      String continuation,
      {MusicPage? page}) async {
    final json = _map(await _get('more', {
      'c': continuation,
      if (page != null) 'page': page.id,
    }));
    final next = json['c'];
    return (
      tracks: MusicWire.tracksFrom(json['tr']),
      continuation: next is String && next.isNotEmpty ? next : null,
    );
  }

  @override
  Future<MusicRadio> radio(String videoId,
          {String? playlistId, String? params}) async =>
      MusicWire.radioFrom(await _get('radio', {
        'v': videoId,
        if (playlistId != null) 'pl': playlistId,
        if (params != null) 'params': params,
      }));

  @override
  Future<MusicRadio> radioMore(String continuation,
          {String? playlistId}) async =>
      MusicWire.radioFrom(await _get('radio', {
        'c': continuation,
        if (playlistId != null) 'pl': playlistId,
      }));

  @override
  Future<({String text, String? source})?> lyrics(String videoId) async {
    final json = await _get('lyrics', {'v': videoId});
    if (json is! Map || json['text'] is! String) return null;
    final source = json['source'];
    return (
      text: json['text'] as String,
      source: source is String && source.isNotEmpty ? source : null,
    );
  }

  @override
  Future<List<Object>> library(String browseId, {int pages = 3}) async =>
      MusicWire.itemsFrom(_map(
          await _get('library', {'id': browseId, 'pages': '$pages'}))['items']);

  @override
  Future<void> rate(String videoId, {required bool like}) =>
      _post('rate', {'v': videoId, 'like': like});

  @override
  Future<String?> createPlaylist(String title, List<String> videoIds,
      {String description = ''}) async {
    final json = _map(await _post('playlists',
        {'title': title, 'ids': videoIds, 'description': description}));
    final id = json['id'];
    return id is String && id.isNotEmpty ? id : null;
  }

  @override
  Future<void> addToPlaylist(String playlistId, List<String> videoIds) =>
      _post('playlists/add', {'id': playlistId, 'ids': videoIds});

  @override
  Future<void> addToHistory(String videoId) async {
    try {
      await _post('history', {'v': videoId});
    } on MusicUnavailable {
      // A counted play that didn't reach the box: nothing to tell.
    }
  }

  // --- The songs ---------------------------------------------------------------

  final _audio = <String, MusicAudioStream>{};
  final _audioMissUntil = <String, DateTime>{};
  final _audioPending = <String, Future<MusicAudioStream?>>{};

  /// What a player opens for [videoId]: the box's copy of the song (its HLS
  /// audio playlist, every piece fetched by the box), with the song's
  /// loudness levelling. Kept until shortly before the box's links run
  /// out; "none" 2 minutes; one lookup per song at a time.
  Future<MusicAudioStream?> audio(String videoId) {
    final kept = _audio[videoId];
    if (kept != null && kept.until.isAfter(_now())) return Future.value(kept);
    final miss = _audioMissUntil[videoId];
    if (miss != null && miss.isAfter(_now())) return Future.value();
    return _audioPending.putIfAbsent(videoId, () async {
      MusicAudioStream? stream;
      try {
        final json = _map(
            await _get('audio', {'v': videoId}, const Duration(seconds: 10)));
        stream = _streamOf(json);
      } on MusicUnavailable catch (e) {
        debugPrint('MusicServer: no audio for $videoId ($e)');
      }
      if (_audio.length >= 200) _audio.remove(_audio.keys.first);
      if (stream == null) {
        _audioMissUntil[videoId] = _now().add(const Duration(minutes: 2));
      } else {
        _audio[videoId] = stream;
        _audioMissUntil.remove(videoId);
      }
      return stream;
    }).whenComplete(() => _audioPending.remove(videoId));
  }

  /// The box's answer as what the players open: its playlist links with
  /// this sign-in's token (the players add no headers).
  MusicAudioStream? _streamOf(Map json) {
    Uri? link(Object? path) {
      if (path is! String || path.isEmpty) return null;
      final uri = Uri.parse('$base$path');
      return uri
          .replace(queryParameters: {...uri.queryParameters, 'api_key': token});
    }

    final playlist = link(json['u']);
    if (playlist == null) return null;
    final until = json['x'];
    final gain = json['g'];
    final seconds = json['d'];
    return MusicAudioStream(
      playlist: playlist,
      saverPlaylist: link(json['us']),
      until: until is int
          ? DateTime.fromMillisecondsSinceEpoch(until)
          : _now().add(const Duration(hours: 1)),
      gainDb: gain is num ? gain.toDouble() : 0,
      duration:
          seconds is int && seconds > 0 ? Duration(seconds: seconds) : null,
    );
  }

  /// A song whose copy stopped working: the next [audio] asks the box
  /// again. A song the box couldn't give stays missed its 2 minutes (the
  /// player's retry would wait another timeout on a box that's off).
  void forgetAudio(String videoId) {
    _audio.remove(videoId);
  }
}
