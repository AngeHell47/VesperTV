// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../l10n/l10n.dart';
import '../../models/viewer_profile.dart';
import '../../utils/hls_playlist.dart';
import '../music/music_catalog.dart';
import '../music/music_models.dart';
import '../music/music_proof.dart';
import '../music/music_wire.dart';
import '../storage_service.dart';
import '../youtube_streams.dart' show MusicAudioStream;
import 'music_server_keep_awake.dart';

/// A song's sound as the box's own V-Musik opens it.
typedef MusicServerAudio = Future<MusicAudioStream?> Function(String id);

/// V-Musik settings > V-Musik server: this box or computer shares its
/// V-Musik with VesperTV on an iPhone, iPad or Apple TV, which has no
/// V-Musik of its own (owner, 2026-12-06: "use this box as a V-Musik
/// server. That gives them a login? ... They log that login into media hub
/// jellyfin server"). dev-notes/vmusik-server.md.
///
/// A small Jellyfin-style server on [port] (every network: the home Wi-Fi
/// and Tailscale, for the car and the gym): Jellyfin's own sign-in calls,
/// so Media Hub adds it like any Jellyfin server, then VesperTV's music
/// calls under `/VesperMusic/v1/` answered by the signed-in profile's
/// V-Musik ([catalogFor]: its own account when it linked one, kids profiles
/// in Restricted Mode). Songs pass through the box: their links only answer
/// the address that asked, so `/Audio/<id>/main.m3u8` is the song's playlist
/// with each piece pointed back here (`/Audio/<id>/seg`, signed so the box
/// fetches only what it handed out).
///
/// Each profile is a login: its name and a password made here
/// ([passwordFor], [newPassword]). The settings, passwords and signed-in
/// devices are this device's only (`AppConstants.keyMusicServer`).
class MusicServer extends ChangeNotifier {
  MusicServer({
    required StorageService storage,
    required List<ViewerProfile> Function() profiles,
    required MusicCatalog Function(String profileId) catalogFor,
    required MusicServerAudio audio,
    void Function(String videoId)? forgetAudio,
    http.Client? upstream,
    Future<String> Function()? deviceName,
    DateTime Function()? now,
    this.defaultPort = 8097,
  })  : _storage = storage,
        _profiles = profiles,
        _catalogFor = catalogFor,
        _audio = audio,
        _forgetAudio = forgetAudio ?? ((_) {}),
        _upstream = upstream ?? http.Client(),
        _deviceName = deviceName ?? (() async => ''),
        _now = now ?? DateTime.now;

  /// This device's server, set by the app root (Android and computers).
  static MusicServer? instance;

  final StorageService _storage;
  final List<ViewerProfile> Function() _profiles;
  final MusicCatalog Function(String profileId) _catalogFor;
  final MusicServerAudio _audio;
  final void Function(String videoId) _forgetAudio;
  final http.Client _upstream;
  final Future<String> Function() _deviceName;
  final DateTime Function() _now;
  final int defaultPort;

  Map<String, Object?> _settings = const {};
  HttpServer? _server;
  String _name = '';
  final _catalogs = <String, MusicCatalog>{};
  final _pages = <String, MusicPage>{};
  final _failures = <String, List<DateTime>>{};

  /// `/VesperMusic/v1/prove` asks in the last minute, per address and in
  /// all ([_prove]'s rate limit).
  final _proves = <String, List<DateTime>>{};
  final _provesAll = <DateTime>[];

  /// Why the server couldn't start (its port taken...), or null.
  String? error;

  /// When a song's sound last went out (a playlist or a piece of it).
  DateTime? lastAudioAt;

  /// Someone plays from this server now (sound asked in the last 90 s; a
  /// player asks for the next piece every few seconds). Windows keeps the
  /// PC awake meanwhile (DesktopTray).
  bool get listening {
    final at = lastAudioAt;
    return at != null && _now().difference(at) < const Duration(seconds: 90);
  }

  /// Android keeps the box awake for it now (its foreground service runs);
  /// false elsewhere, or when Android refused while VesperTV wasn't on
  /// screen ([resumed] asks again).
  bool keptAwake = false;

  bool get on => _settings['on'] == true;

  /// The server answers now.
  bool get running => _server != null;

  /// The port it answers on (the one asked for, or the next free one).
  int get port => _server?.port ?? _wantedPort;

  int get _wantedPort {
    final p = _settings['port'];
    return p is int && p > 0 && p < 65536 ? p : defaultPort;
  }

  String get serverId => _text('id') ?? '';

  String? _text(String key) {
    final v = _settings[key];
    return v is String && v.isNotEmpty ? v : null;
  }

  Map<String, Object?> _mapOf(String key) {
    final v = _settings[key];
    return v is Map ? v.cast<String, Object?>() : <String, Object?>{};
  }

  /// Reads the settings and starts the server when it's on.
  Future<void> load() async {
    _settings = Map.of(_storage.getMusicServer());
    var changed = false;
    if (_text('id') == null) {
      _settings['id'] = _random(16);
      changed = true;
    }
    if (_text('k') == null) {
      _settings['k'] = _random(32);
      changed = true;
    }
    if (changed) await _save();
    if (on) await _start();
    notifyListeners();
  }

  Future<void> _save() => _storage.setMusicServer(_settings);

  /// V-Musik settings' switch.
  Future<void> setOn(bool value) async {
    if (_settings.isEmpty) await load();
    _settings = {..._settings, 'on': value};
    await _save();
    if (value) {
      await _start();
    } else {
      await _stop();
    }
    notifyListeners();
  }

  /// [profileId]'s password, made the first time it's asked.
  String passwordFor(String profileId) {
    final all = _mapOf('pw');
    final kept = all[profileId];
    if (kept is String && kept.isNotEmpty) return kept;
    final made = _newPassword();
    _settings = {
      ..._settings,
      'pw': {...all, profileId: made}
    };
    unawaited(_save());
    return made;
  }

  /// A new password for [profileId]: the devices that signed in with the
  /// old one have to sign in again.
  Future<String> newPassword(String profileId) async {
    final made = _newPassword();
    final tokens = _mapOf('tk')
      ..removeWhere((_, v) => v is Map && v['p'] == profileId);
    _settings = {
      ..._settings,
      'pw': {..._mapOf('pw'), profileId: made},
      'tk': tokens,
    };
    await _save();
    notifyListeners();
    return made;
  }

  /// The devices signed in as [profileId] (their names).
  List<String> devicesOf(String profileId) => [
        for (final v in _mapOf('tk').values)
          if (v is Map && v['p'] == profileId) '${v['d'] ?? ''}',
      ];

  /// The addresses an iPhone or Apple TV reaches this device on: its home
  /// network ones, then Tailscale's (100.64.0.0/10) for away from home.
  Future<List<({String address, bool tailscale})>> addresses() async {
    final found = <({String address, bool tailscale})>[];
    try {
      final interfaces = await NetworkInterface.list(
          type: InternetAddressType.IPv4, includeLoopback: false);
      for (final i in interfaces) {
        for (final a in i.addresses) {
          final b = a.rawAddress;
          if (b.length != 4) continue;
          final tailscale = b[0] == 100 && (b[1] & 0xC0) == 64;
          final private = b[0] == 10 ||
              (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
              (b[0] == 192 && b[1] == 168);
          if (tailscale || private) {
            found.add((address: a.address, tailscale: tailscale));
          }
        }
      }
    } catch (_) {}
    found.sort(
        (a, b) => a.tailscale == b.tailscale ? 0 : (a.tailscale ? 1 : -1));
    return found;
  }

  Future<void> _start() async {
    if (_server != null) return;
    error = null;
    HttpServer? server;
    for (final p in [
      for (var i = 0; i < 6; i++) _wantedPort + i,
    ]) {
      try {
        server = await HttpServer.bind(InternetAddress.anyIPv4, p);
        break;
      } on SocketException {
        continue;
      }
    }
    if (server == null) {
      error = 'port $_wantedPort';
      debugPrint('MusicServer: no free port from $_wantedPort');
      return;
    }
    _server = server;
    _name = await _deviceName();
    server.listen((request) => unawaited(_handle(request)));
    debugPrint('MusicServer: on, port ${server.port}');
    await _keepAwake();
  }

  /// Android: the foreground service that keeps the box and its Wi-Fi
  /// awake while the server is on (MusicServerService.kt). Computers keep
  /// their own sleep settings.
  Future<void> _keepAwake() async {
    keptAwake = await MusicServerKeepAwake.start(
      title: tr('V-Musik server is on'),
      text: tr('Phones and Apple TVs can play V-Musik from this device.'),
      channelName: tr('V-Musik server'),
    );
    notifyListeners();
  }

  /// The app came back on screen: Android 12+ refuses to start the
  /// keep-awake service while VesperTV isn't on screen (a launch in the
  /// background), so it's asked again now; it also restarts a server whose
  /// socket the system closed.
  Future<void> resumed() async {
    if (!on) return;
    if (_server == null) {
      await _start();
      notifyListeners();
      return;
    }
    if (!keptAwake) await _keepAwake();
  }

  Future<void> _stop() async {
    final server = _server;
    _server = null;
    await server?.close(force: true);
    await MusicServerKeepAwake.stop();
    keptAwake = false;
    debugPrint('MusicServer: off');
  }

  @override
  void dispose() {
    unawaited(_stop());
    super.dispose();
  }

  // --- Requests ----------------------------------------------------------------

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      final segments = request.uri.pathSegments
          .where((s) => s.isNotEmpty)
          .map((s) => s.toLowerCase())
          .toList();
      final path = segments.join('/');
      switch ((request.method, path)) {
        case ('GET', 'system/info/public'):
          return await _json(response, _publicInfo());
        case (_, 'system/ping'):
          response.headers.contentType = ContentType.text;
          response.write('Jellyfin Server');
          return await response.close();
        case ('POST', 'users/authenticatebyname'):
          return await _signIn(request);
        // No sign-in: the iPhone asks before it sends one (MusicProof).
        case ('GET', 'vespermusic/v1/prove'):
          return await _prove(request);
      }
      final session = _sessionOf(request);
      if (session == null) {
        response.statusCode = HttpStatus.unauthorized;
        return await response.close();
      }
      if (segments.length >= 3 &&
          segments[0] == 'audio' &&
          request.method == 'GET') {
        final id =
            request.uri.pathSegments.where((s) => s.isNotEmpty).elementAt(1);
        if (segments[2] == 'main.m3u8') {
          return await _playlist(request, id, session);
        }
        if (segments[2] == 'seg') return await _segment(request, id);
      }
      if (segments.length >= 3 &&
          segments[0] == 'vespermusic' &&
          segments[1] == 'v1') {
        return await _music(request, segments.sublist(2).join('/'), session);
      }
      switch ((request.method, path)) {
        case ('GET', 'system/info'):
          return await _json(response, _publicInfo());
        case ('GET', 'users/me'):
          return await _json(response, _user(session.profile));
        case ('GET', 'userviews'):
          return await _json(response, _views());
      }
      if (request.method == 'GET' &&
          segments.length >= 2 &&
          segments[0] == 'users' &&
          segments[1] == session.userId) {
        if (segments.length == 2) {
          return await _json(response, _user(session.profile));
        }
        if (segments.length == 3 && segments[2] == 'views') {
          return await _json(response, _views());
        }
      }
      response.statusCode = HttpStatus.notFound;
      await response.close();
    } catch (e) {
      debugPrint('MusicServer: ${request.method} ${request.uri.path} '
          'failed (${e.runtimeType})');
      try {
        response.statusCode = HttpStatus.internalServerError;
        await response.close();
      } catch (_) {}
    }
  }

  Future<void> _json(HttpResponse response, Object? body,
      {int status = HttpStatus.ok}) {
    response.statusCode = status;
    response.headers.contentType = ContentType.json;
    response.add(utf8.encode(jsonEncode(body)));
    return response.close();
  }

  Map<String, Object?> _publicInfo() => {
        'LocalAddress': '',
        'ServerName': _name.isEmpty ? 'V-Musik' : 'V-Musik ($_name)',
        'Version': '10.10.7',
        'ProductName': 'Jellyfin Server',
        'OperatingSystem': '',
        'Id': serverId,
        'StartupWizardCompleted': true,
        // VesperTV tells a V-Musik server from a plain Jellyfin by this.
        'VesperMusic': 1,
      };

  String _userId(String profileId) => sha1
      .convert(utf8.encode('vmusik|$serverId|$profileId'))
      .toString()
      .substring(0, 32);

  Map<String, Object?> _user(ViewerProfile profile) => {
        'Name': profile.name,
        'ServerId': serverId,
        'Id': _userId(profile.id),
        'HasPassword': true,
        'HasConfiguredPassword': true,
        'EnableAutoLogin': false,
        'Policy': {
          'IsAdministrator': false,
          'IsDisabled': false,
          'EnableMediaPlayback': true,
          'EnableAudioPlaybackTranscoding': false,
        },
        'Configuration': const <String, Object?>{},
      };

  Map<String, Object?> _views() => {
        'Items': [
          {
            'Name': 'V-Musik',
            'ServerId': serverId,
            'Id': 'vmusik',
            'CollectionType': 'music',
            'Type': 'CollectionFolder',
            'IsFolder': true,
          }
        ],
        'TotalRecordCount': 1,
        'StartIndex': 0,
      };

  // --- Sign-in -----------------------------------------------------------------

  static final _tokenAttribute =
      RegExp(r'Token="([^"]*)"', caseSensitive: false);
  static final _deviceAttribute =
      RegExp(r'(?:^|[ ,])Device="([^"]*)"', caseSensitive: false);

  String _client(HttpRequest request) =>
      request.connectionInfo?.remoteAddress.address ?? '';

  /// 10 wrong passwords within 15 minutes from one address: that address
  /// waits out the 15 minutes.
  bool _blocked(String client) {
    final cutoff = _now().subtract(const Duration(minutes: 15));
    final list = _failures[client]?..removeWhere((t) => t.isBefore(cutoff));
    if (list != null && list.isEmpty) _failures.remove(client);
    return list != null && list.length >= 10;
  }

  /// A request's body as text: at most [limit] bytes, no pause longer than
  /// 10 s; null when it's bigger or slower (nobody signs in with a
  /// megabyte, and nobody is let to hold the box's memory that way).
  static Future<String?> _readBody(HttpRequest request,
      {int limit = 64 * 1024}) async {
    final bytes = BytesBuilder(copy: false);
    try {
      await for (final chunk in request.timeout(const Duration(seconds: 10))) {
        bytes.add(chunk);
        if (bytes.length > limit) return null;
      }
    } catch (_) {
      return null;
    }
    return utf8.decode(bytes.takeBytes(), allowMalformed: true);
  }

  Future<void> _signIn(HttpRequest request) async {
    final client = _client(request);
    if (_blocked(client)) {
      return _json(request.response, {'error': 'wait'},
          status: HttpStatus.tooManyRequests);
    }
    // Counted before the body is read, so requests sent together can't all
    // slip past the limit; a right password takes only its own back.
    final attempt = _now();
    if (_failures.length > 500 && !_failures.containsKey(client)) {
      _failures.remove(_failures.keys.first);
    }
    (_failures[client] ??= []).add(attempt);
    Map? body;
    final text = await _readBody(request);
    if (text == null) {
      request.response.statusCode = HttpStatus.requestEntityTooLarge;
      return request.response.close();
    }
    try {
      final json = jsonDecode(text);
      if (json is Map) body = json;
    } catch (_) {}
    final user = '${body?['Username'] ?? ''}'.trim().toLowerCase();
    final pw = '${body?['Pw'] ?? ''}';
    ViewerProfile? profile;
    for (final p in _profiles()) {
      if (p.name.trim().toLowerCase() == user ||
          p.displayName.trim().toLowerCase() == user) {
        profile = p;
        break;
      }
    }
    final expected = profile == null ? null : _mapOf('pw')[profile.id];
    if (profile == null ||
        expected is! String ||
        expected.isEmpty ||
        !_sameText(expected, pw)) {
      debugPrint('MusicServer: a sign-in was refused');
      request.response.statusCode = HttpStatus.unauthorized;
      return request.response.close();
    }
    _failures[client]?.remove(attempt);
    final auth = request.headers.value('x-emby-authorization') ??
        request.headers.value('authorization') ??
        '';
    final device = _deviceAttribute.firstMatch(auth)?[1] ?? '';
    final token = _random(16);
    _settings = {
      ..._settings,
      'tk': _keptTokens({
        ..._mapOf('tk'),
        token: {
          'p': profile.id,
          'd': device,
          't': _now().millisecondsSinceEpoch,
        }
      }),
    };
    await _save();
    notifyListeners();
    debugPrint('MusicServer: ${profile.name} signed in'
        '${device.isEmpty ? '' : ' from $device'}');
    final userId = _userId(profile.id);
    return _json(request.response, {
      'User': _user(profile),
      'SessionInfo': {
        'Id': _random(8),
        'UserId': userId,
        'UserName': profile.name,
        'DeviceName': device,
      },
      'AccessToken': token,
      'ServerId': serverId,
    });
  }

  /// This box proves it issued a sign-in, without that sign-in being sent
  /// ([MusicProof]): `n` = the iPhone's nonce, `t` = the sign-in's
  /// [MusicProof.lookup] for that nonce. 429 past 20 asks a minute from one address (200
  /// in all); 403 for a sign-in this box doesn't keep; else the answer.
  Future<void> _prove(HttpRequest request) async {
    final response = request.response;
    final now = _now();
    final cutoff = now.subtract(const Duration(minutes: 1));
    final client = request.connectionInfo?.remoteAddress.address ?? '';
    final mine = (_proves[client] ??= [])
      ..removeWhere((t) => t.isBefore(cutoff));
    _provesAll.removeWhere((t) => t.isBefore(cutoff));
    if (mine.length >= 20 || _provesAll.length >= 200) {
      response.statusCode = HttpStatus.tooManyRequests;
      return response.close();
    }
    mine.add(now);
    _provesAll.add(now);
    if (_proves.length > 500) {
      _proves.removeWhere((_, v) => v.every((t) => t.isBefore(cutoff)));
    }
    final q = request.uri.queryParameters;
    final nonce = q['n'];
    final id = q['t'];
    if (!MusicProof.validNonce(nonce) || !MusicProof.validTokenId(id)) {
      response.statusCode = HttpStatus.badRequest;
      return response.close();
    }
    String? token;
    for (final t in _mapOf('tk').keys) {
      if (MusicProof.same(MusicProof.lookup(t, nonce!), id!)) token = t;
    }
    if (token == null) {
      response.statusCode = HttpStatus.forbidden;
      return response.close();
    }
    return _json(response,
        {'id': serverId, 'p': MusicProof.answer(token, nonce!, serverId)});
  }

  /// The newest 10 sign-ins of each profile (a device signing in again
  /// makes a new one: the oldest go).
  static Map<String, Object?> _keptTokens(Map<String, Object?> all) {
    int at(Object? v) => v is Map && v['t'] is int ? v['t'] as int : 0;
    final byProfile = <Object?, List<String>>{};
    for (final e in all.entries) {
      final v = e.value;
      byProfile.putIfAbsent(v is Map ? v['p'] : null, () => []).add(e.key);
    }
    final kept = <String, Object?>{};
    for (final tokens in byProfile.values) {
      tokens.sort((a, b) => at(all[b]).compareTo(at(all[a])));
      for (final t in tokens.take(10)) {
        kept[t] = all[t];
      }
    }
    return kept;
  }

  /// The same text, compared in a time that doesn't tell where it differs.
  static bool _sameText(String a, String b) {
    final x = utf8.encode(a);
    final y = utf8.encode(b);
    var diff = x.length ^ y.length;
    for (var i = 0; i < x.length && i < y.length; i++) {
      diff |= x[i] ^ y[i];
    }
    return diff == 0;
  }

  _Session? _sessionOf(HttpRequest request) {
    final headers = request.headers;
    final auth = headers.value('authorization') ??
        headers.value('x-emby-authorization') ??
        '';
    final query = request.uri.queryParameters;
    final token = _tokenAttribute.firstMatch(auth)?[1] ??
        headers.value('x-emby-token') ??
        headers.value('x-mediabrowser-token') ??
        query['api_key'] ??
        query['ApiKey'] ??
        query['apikey'];
    if (token == null || token.isEmpty) return null;
    final kept = _mapOf('tk')[token];
    if (kept is! Map) return null;
    final id = kept['p'];
    for (final p in _profiles()) {
      if (p.id == id) {
        return _Session(profile: p, userId: _userId(p.id), token: token);
      }
    }
    return null;
  }

  // --- Music -------------------------------------------------------------------

  MusicCatalog _catalog(String profileId) =>
      _catalogs.putIfAbsent(profileId, () => _catalogFor(profileId));

  Future<void> _music(
      HttpRequest request, String call, _Session session) async {
    final q = request.uri.queryParameters;
    final catalog = _catalog(session.profile.id);
    Map body = const {};
    if (request.method == 'POST') {
      final text = await _readBody(request, limit: 256 * 1024);
      if (text == null) {
        request.response.statusCode = HttpStatus.requestEntityTooLarge;
        return request.response.close();
      }
      try {
        final json = jsonDecode(text);
        if (json is Map) body = json;
      } catch (_) {}
    }
    List<String> ids(Object? list) => [
          for (final v in list is List ? list : const [])
            if (v is String && v.isNotEmpty) v,
        ];
    final pageKey = '${session.profile.id}|';
    try {
      final Object? answer = switch ((request.method, call)) {
        ('GET', 'info') => {
            // 2: answers /VesperMusic/v1/prove (MusicProof).
            'v': 2,
            'name': _name,
            'signedIn': catalog.signedIn,
            'kids': session.profile.isRestricted,
            // Where else this device answers (home network, Tailscale): the
            // iPhone keeps them and moves when one stops answering.
            'addrs': [
              for (final a in await addresses()) 'http://${a.address}:$port'
            ],
          },
        ('GET', 'home') => {'sh': MusicWire.shelves(await catalog.home())},
        // A country's charts (Personalize on the iPhone / Apple TV): an older
        // server leaves `c` out and answers its own.
        ('GET', 'charts') => {
            'sh': MusicWire.shelves(await catalog.charts(
                country: RegExp(r'^[A-Z]{2}$').hasMatch(q['c'] ?? '')
                    ? q['c']
                    : null))
          },
        ('GET', 'new') => {
            'sh': MusicWire.shelves(await catalog.newReleases())
          },
        ('GET', 'moods') => {
            'items': [
              for (final c in await catalog.moods()) MusicWire.collection(c)
            ]
          },
        ('GET', 'page') => await () async {
            final page = await catalog.page(q['id'] ?? '', params: q['params']);
            if (_pages.length >= 64) _pages.remove(_pages.keys.first);
            _pages['$pageKey${page.id}'] = page;
            return MusicWire.page(page);
          }(),
        ('GET', 'more') => await () async {
            final more = await catalog.more(q['c'] ?? '',
                page: _pages['$pageKey${q['page'] ?? ''}']);
            return {
              'tr': MusicWire.tracks(more.tracks),
              if (more.continuation != null) 'c': more.continuation,
            };
          }(),
        ('GET', 'search') => MusicWire.search(q['params'] == null
            ? await catalog.search(q['q'] ?? '')
            : await catalog.searchFiltered(q['q'] ?? '', q['params']!)),
        ('GET', 'songs') => {
            'tr': MusicWire.tracks(await catalog.searchSongs(q['q'] ?? ''))
          },
        ('GET', 'suggest') => await () async {
            final s = await catalog.suggestions(q['q'] ?? '');
            return {'w': s.words, 'items': MusicWire.items(s.items)};
          }(),
        ('GET', 'radio') => MusicWire.radio(q['c'] != null
            ? await catalog.radioMore(q['c']!, playlistId: q['pl'])
            : await catalog.radio(q['v'] ?? '',
                playlistId: q['pl'], params: q['params'])),
        ('GET', 'lyrics') => await () async {
            final lyrics = await catalog.lyrics(q['v'] ?? '');
            return lyrics == null
                ? null
                : {'text': lyrics.text, 'source': lyrics.source};
          }(),
        ('GET', 'library') => {
            'items': MusicWire.items(await catalog.library(q['id'] ?? '',
                pages: (int.tryParse(q['pages'] ?? '') ?? 3).clamp(0, 10)))
          },
        ('POST', 'rate') => await () async {
            await catalog.rate('${body['v'] ?? ''}',
                like: body['like'] == true);
            return const <String, Object?>{};
          }(),
        ('POST', 'playlists') => {
            'id': await catalog.createPlaylist(
                '${body['title'] ?? ''}', ids(body['ids']),
                description: '${body['description'] ?? ''}')
          },
        ('POST', 'playlists/add') => await () async {
            await catalog.addToPlaylist(
                '${body['id'] ?? ''}', ids(body['ids']));
            return const <String, Object?>{};
          }(),
        ('POST', 'history') => await () async {
            await catalog.addToHistory('${body['v'] ?? ''}');
            return const <String, Object?>{};
          }(),
        ('GET', 'audio') => await _audioInfo(q['v'] ?? ''),
        _ => _notFound,
      };
      request.response.headers
          .set('x-vesper-signed-in', catalog.signedIn ? '1' : '0');
      if (identical(answer, _notFound)) {
        request.response.statusCode = HttpStatus.notFound;
        return await request.response.close();
      }
      return await _json(request.response, answer);
    } on MusicUnavailable catch (e) {
      return _json(request.response, {'error': e.why},
          status: HttpStatus.serviceUnavailable);
    }
  }

  static const _notFound = Object();

  static final _songId = RegExp(r'^[A-Za-z0-9_-]{11}$');

  Future<Object?> _audioInfo(String id) async {
    if (!_songId.hasMatch(id)) throw const MusicUnavailable('no song');
    final stream = await _audio(id);
    if (stream == null) throw const MusicUnavailable('no sound');
    return {
      'u': '/Audio/$id/main.m3u8',
      if (stream.saverPlaylist != null) 'us': '/Audio/$id/main.m3u8?saver=1',
      'g': stream.gainDb,
      if (stream.duration != null) 'd': stream.duration!.inSeconds,
      // A little before the box's own links run out.
      'x': stream.until.millisecondsSinceEpoch,
    };
  }

  // --- Sound -------------------------------------------------------------------

  String _sign(String id, String link) => base64Url
      .encode(Hmac(sha256, utf8.encode(_text('k') ?? ''))
          .convert(utf8.encode('$id|$link'))
          .bytes)
      .substring(0, 22);

  Future<void> _playlist(
      HttpRequest request, String id, _Session session) async {
    final response = request.response;
    if (!_songId.hasMatch(id)) {
      response.statusCode = HttpStatus.notFound;
      return response.close();
    }
    final saver = request.uri.queryParameters['saver'] == '1';
    lastAudioAt = _now();
    for (var attempt = 0; attempt < 2; attempt++) {
      final stream = await _audio(id);
      if (stream == null) break;
      final source = stream.playlistFor(saver: saver);
      http.Response upstream;
      try {
        upstream =
            await _upstream.get(source).timeout(const Duration(seconds: 10));
      } catch (_) {
        break;
      }
      if (upstream.statusCode != 200) {
        // Links that ran out: ask again once.
        _forgetAudio(id);
        continue;
      }
      final text = rewriteHlsPlaylist(
          utf8.decode(upstream.bodyBytes, allowMalformed: true), source,
          (link) {
        final u = base64Url.encode(utf8.encode('$link'));
        return Uri(path: '/Audio/$id/seg', queryParameters: {
          'u': u,
          's': _sign(id, u),
          'api_key': session.token,
        }).toString();
      });
      response.headers.contentType =
          ContentType('application', 'vnd.apple.mpegurl', charset: 'utf-8');
      response.headers.set('cache-control', 'no-store');
      response.add(utf8.encode(text));
      return response.close();
    }
    response.statusCode = HttpStatus.badGateway;
    await response.close();
  }

  Future<void> _segment(HttpRequest request, String id) async {
    final response = request.response;
    final q = request.uri.queryParameters;
    final u = q['u'] ?? '';
    if (u.isEmpty || q['s'] != _sign(id, u)) {
      response.statusCode = HttpStatus.forbidden;
      return response.close();
    }
    lastAudioAt = _now();
    final Uri link;
    try {
      link = Uri.parse(utf8.decode(base64Url.decode(u)));
    } catch (_) {
      response.statusCode = HttpStatus.badRequest;
      return response.close();
    }
    final upstream = http.Request('GET', link);
    final range = request.headers.value('range');
    if (range != null) upstream.headers['range'] = range;
    final http.StreamedResponse answer;
    try {
      answer =
          await _upstream.send(upstream).timeout(const Duration(seconds: 15));
    } catch (_) {
      response.statusCode = HttpStatus.badGateway;
      return response.close();
    }
    if (answer.statusCode >= 400) {
      // The song's links ran out: the next playlist asks for new ones.
      if (answer.statusCode == 403 || answer.statusCode == 410) {
        _forgetAudio(id);
      }
      await answer.stream.drain<void>();
      response.statusCode = HttpStatus.gone;
      return response.close();
    }
    response.statusCode = answer.statusCode;
    for (final name in const [
      'content-type',
      'content-length',
      'content-range',
      'accept-ranges',
    ]) {
      final v = answer.headers[name];
      if (v != null) response.headers.set(name, v);
    }
    try {
      // A piece whose source stops sending gives up after 20 s.
      await response
          .addStream(answer.stream.timeout(const Duration(seconds: 20)));
    } catch (_) {
      // The player went away mid-piece.
    }
    await response.close();
  }

  static final _rng = Random.secure();

  static String _random(int bytes) => [
        for (var i = 0; i < bytes; i++)
          _rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ].join();

  /// "kq7m-2xpd": no look-alike letters (typed on a phone or a TV).
  static String _newPassword() {
    const letters = 'abcdefghjkmnpqrstuvwxyz23456789';
    String four() => [
          for (var i = 0; i < 4; i++) letters[_rng.nextInt(letters.length)]
        ].join();
    return '${four()}-${four()}';
  }
}

class _Session {
  const _Session(
      {required this.profile, required this.userId, required this.token});

  final ViewerProfile profile;
  final String userId;
  final String token;
}
