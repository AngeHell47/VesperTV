import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/services/mpv_tls_fallback.dart';
import 'package:nox_iptv/services/playlist_dns.dart';
import 'package:nox_iptv/services/playlist_dns_relay.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A playlist's DNS on Apple TV / iPhone (owner, 2026-12-05: "Do one and two
/// completely"): mpv and AetherEngine look names up themselves, so a stream
/// of a playlist with its own DNS goes through the app's loopback relay,
/// which reaches the provider (and a redirect's host, and every HLS segment's)
/// by that DNS.
void main() {
  final dns = PlaylistDns.instance;
  final relay = PlaylistDnsRelay.instance;
  late StorageService storage;
  late HttpServer provider;
  late int port;
  final asked = <String>[];
  final seen = <HttpHeaders>[];
  late Completer<void> slowClosed;
  final ts = List<int>.generate(300000, (i) => i % 251);

  setUp(() async {
    dns.debugReset();
    await relay.debugReset();
    relay.debugUsed = true;
    asked.clear();
    seen.clear();
    slowClosed = Completer<void>();
    SharedPreferences.setMockInitialValues({});
    storage = StorageService();
    await storage.init();
    dns.attach(storage);
    provider = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    port = provider.port;
    provider.listen((r) async {
      seen.add(r.headers);
      final res = r.response;
      switch (r.uri.path) {
        case '/live/u/p/1.ts':
          res.headers.contentType = ContentType('video', 'mp2t');
          res.headers.set('accept-ranges', 'bytes');
          final range = r.headers.value('range');
          if (range != null) {
            final from = int.parse(range.split('=')[1].split('-')[0]);
            res.statusCode = 206;
            res.headers.set(
                'content-range', 'bytes $from-${ts.length - 1}/${ts.length}');
            res.contentLength = ts.length - from;
            res.add(ts.sublist(from));
          } else {
            res.contentLength = ts.length;
            res.add(ts);
          }
        case '/hls/index.m3u8':
          res.headers.contentType = ContentType('application', 'x-mpegURL');
          res.write('#EXTM3U\n'
              '#EXT-X-STREAM-INF:BANDWIDTH=800000\n'
              'low/index.m3u8\n'
              '#EXT-X-STREAM-INF:BANDWIDTH=3000000\n'
              'http://cdn.test:$port/high/index.m3u8?t=1\n');
        case '/hls/low/index.m3u8':
          // Some servers send playlists as text/plain.
          res.headers.contentType = ContentType.text;
          res.write('﻿#EXTM3U\n'
              '#EXT-X-TARGETDURATION:6\n'
              '#EXT-X-SESSION-KEY:METHOD=SAMPLE-AES,URI="skd://abc"\n'
              '#EXT-X-KEY:METHOD=AES-128,URI="key.bin",IV=0x1\n'
              '#EXT-X-MAP:URI="init.mp4"\n'
              '#EXTINF:6.0,\n'
              'seg1.ts\n'
              '#EXTINF:6.0,\n'
              'http://cdn.test:$port/abs/seg2.ts\n');
        case '/abs/seg2.ts':
          res.add(utf8.encode('segment two from ${r.headers.host}'));
        case '/redirect':
          res.statusCode = 302;
          res.headers
              .set('location', 'http://other-cdn.test:$port/live/u/p/1.ts');
        case '/slow':
          res.headers.contentType = ContentType('video', 'mp2t');
          res.bufferOutput = false;
          final timer = Timer.periodic(const Duration(milliseconds: 20), (_) {
            try {
              res.add(List<int>.filled(1880, 0x47));
            } catch (_) {}
          });
          res.done.then((_) {}, onError: (Object _) {}).whenComplete(() {
            timer.cancel();
            if (!slowClosed.isCompleted) slowClosed.complete();
          });
          return;
        default:
          res.statusCode = 404;
      }
      await res.close();
    });
    // "Cloudflare" / "Google": every name is this test's provider.
    dns.debugAsk = (service, host) async {
      asked.add('${service.name}:$host');
      return ([InternetAddress.loopbackIPv4], const Duration(minutes: 5));
    };
    dns.debugSystemLookup =
        (host) async => throw SocketException('no such host $host');
  });

  tearDown(() async {
    await provider.close(force: true);
    await relay.debugReset();
    dns.debugReset();
  });

  Channel channel(String url,
          {String playlistId = 'p1',
          String rawId = '1',
          Map<String, String> headers = const {}}) =>
      Channel(
          id: '$playlistId::$rawId',
          rawId: rawId,
          playlistId: playlistId,
          name: 'One',
          group: 'G',
          url: url,
          httpHeaders: headers);

  /// The player: a plain client to the relay's loopback address.
  Future<(int, HttpHeaders, List<int>)> play(String url,
      {Map<String, String> headers = const {}, String method = 'GET'}) async {
    final client = HttpClient();
    try {
      final request = await client.openUrl(method, Uri.parse(url));
      headers.forEach(request.headers.set);
      final response = await request.close();
      final body = await response.fold<List<int>>([], (a, b) => a..addAll(b));
      return (response.statusCode, response.headers, body);
    } finally {
      client.close(force: true);
    }
  }

  test('System (found by the system or not yet missed): opens directly',
      () async {
    final url = 'http://blocked-provider.test:$port/live/u/p/1.ts';
    expect(await relay.urlFor(channel(url), url), url);
  });

  test(
      'Cloudflare: the stream comes through the relay, bytes and ranges intact',
      () async {
    await dns.setChoice('p1', PlaylistDnsChoice.cloudflare);
    final url = 'http://blocked-provider.test:$port/live/u/p/1.ts';
    final open = await relay.urlFor(channel(url), url);
    expect(open, startsWith('http://127.0.0.1:'));
    expect(open, endsWith('/1.ts'), reason: 'the file name stays last');
    final (status, headers, body) = await play(open);
    expect(status, 200);
    expect(body, ts);
    expect(headers.contentType?.mimeType, 'video/mp2t');
    expect(asked, ['cloudflare:blocked-provider.test']);
    final (s2, h2, b2) = await play(open, headers: {'Range': 'bytes=1000-'});
    expect(s2, 206);
    expect(h2.value('content-range'), 'bytes 1000-299999/300000');
    expect(b2, ts.sublist(1000));
    final (s3, h3, b3) = await play(open, method: 'HEAD');
    expect(s3, 200);
    expect(h3.contentLength, ts.length);
    expect(b3, isEmpty);
  });

  test("the player's headers and the channel's reach the provider, never ours",
      () async {
    await dns.setChoice('p1', PlaylistDnsChoice.google);
    final url = 'http://blocked-provider.test:$port/live/u/p/1.ts';
    final open = await relay.urlFor(
        channel(url, headers: {
          'Referer': 'http://panel.test/',
          'X-VesperTV-DNS': 'google',
        }),
        url);
    await play(open, headers: {'User-Agent': 'VesperTV/1.0 (tvOS)'});
    final h = seen.single;
    expect(h.value('user-agent'), 'VesperTV/1.0 (tvOS)');
    expect(h.value('referer'), 'http://panel.test/');
    expect(h.value('x-vespertv-dns'), isNull);
    expect(h.host, 'blocked-provider.test');
    expect(asked, ['google:blocked-provider.test']);
  });

  test('HLS: variants, keys, init sections and segments come back through it',
      () async {
    await dns.setChoice('p1', PlaylistDnsChoice.cloudflare);
    final url = 'http://blocked-provider.test:$port/hls/index.m3u8';
    final open = await relay.urlFor(channel(url), url);
    final (_, mh, master) = await play(open);
    expect(mh.contentType?.mimeType, 'application/vnd.apple.mpegurl');
    final variants = utf8
        .decode(master)
        .split('\n')
        .where((l) => l.isNotEmpty && !l.startsWith('#'))
        .toList();
    expect(variants, hasLength(2));
    for (final v in variants) {
      expect(v, startsWith('http://127.0.0.1:'));
    }
    expect(variants[0], endsWith('/index.m3u8'));
    final (_, _, media) = await play(variants[0]);
    final text = utf8.decode(media);
    expect(text, contains('URI="skd://abc"'), reason: 'other schemes stay');
    final links = [
      ...RegExp(r'URI="(http[^"]*)"').allMatches(text).map((m) => m[1]!),
      ...text.split('\n').where((l) => l.startsWith('http')),
    ];
    expect(links, hasLength(4)); // key, init, seg1, seg2
    for (final l in links) {
      expect(l, startsWith('http://127.0.0.1:'));
    }
    final (status, _, seg) = await play(links.last);
    expect(status, 200);
    expect(utf8.decode(seg), 'segment two from cdn.test');
    expect(asked, contains('cloudflare:cdn.test'),
        reason: "a segment host's name goes to the playlist's DNS too");
  });

  test("a redirect to another host: followed, that name by the playlist's DNS",
      () async {
    await dns.setChoice('p1', PlaylistDnsChoice.cloudflare);
    final url = 'http://blocked-provider.test:$port/redirect';
    final (status, _, body) = await play(await relay.urlFor(channel(url), url));
    expect(status, 200);
    expect(body, ts);
    expect(asked, contains('cloudflare:other-cdn.test'));
  });

  test('the player leaving frees the provider connection at once', () async {
    await dns.setChoice('p1', PlaylistDnsChoice.cloudflare);
    final url = 'http://blocked-provider.test:$port/slow';
    final open = await relay.urlFor(channel(url), url);
    final client = HttpClient();
    final response = await (await client.getUrl(Uri.parse(open))).close();
    var got = 0;
    final enough = Completer<void>();
    final sub = response.listen((b) {
      got += b.length;
      if (got > 10000 && !enough.isCompleted) enough.complete();
    }, onError: (Object _) {});
    await enough.future.timeout(const Duration(seconds: 10));
    await sub.cancel();
    client.close(force: true);
    await slowClosed.future.timeout(const Duration(seconds: 5));
  });

  test('another address or token: refused', () async {
    await dns.setChoice('p1', PlaylistDnsChoice.cloudflare);
    final url = 'http://blocked-provider.test:$port/live/u/p/1.ts';
    final open = await relay.urlFor(channel(url), url);
    final parts = Uri.parse(open).pathSegments;
    final relayPort = Uri.parse(open).port;
    final (s1, _, _) = await play(
        'http://127.0.0.1:$relayPort/dns/wrong/${parts.skip(2).join('/')}');
    expect(s1, 403);
    final (s2, _, _) = await play(
        'http://127.0.0.1:$relayPort/dns/${parts[1]}/nope/${parts[3]}/1.ts');
    expect(s2, 404);
    expect(seen, isEmpty, reason: 'nothing reached the provider');
  });

  test('Android, Media Hub titles, recordings and other links open as they are',
      () async {
    await dns.setChoice('p1', PlaylistDnsChoice.cloudflare);
    final url = 'http://blocked-provider.test:$port/live/u/p/1.ts';
    expect(
        await relay.urlFor(
            channel(url, rawId: '${Channel.recordingPrefix}1'), url),
        url);
    expect(await relay.urlFor(channel(url, rawId: 'hublive_1'), url), url);
    expect(await relay.urlFor(channel(url, rawId: 'arc_vod_1'), url), url);
    expect(await relay.urlFor(channel('file:///a.ts'), 'file:///a.ts'),
        'file:///a.ts');
    relay.debugUsed = false;
    expect(await relay.urlFor(channel(url), url), url);
  });

  test('System after the system missed the server this run: through the relay',
      () async {
    final url = 'http://flaky.test:$port/live/u/p/1.ts';
    // A playlist load found the name only by Cloudflare / Google.
    final client = PlaylistDnsOverrides().createHttpClient(null);
    expect(dns.streamChoiceFor(channel(url)), isNull);
    try {
      final r = await (await client.getUrl(Uri.parse(url))).close();
      await r.drain<void>();
    } finally {
      client.close(force: true);
    }
    expect(dns.streamChoiceFor(channel(url)), 'auto');
    final (status, _, body) = await play(await relay.urlFor(channel(url), url));
    expect(status, 200);
    expect(body, ts);
  });

  test('startsLikeHls and rewritePlaylist', () {
    expect(PlaylistDnsRelay.startsLikeHls(utf8.encode('#EXTM3U\n')), isTrue);
    expect(
        PlaylistDnsRelay.startsLikeHls(
            [0xEF, 0xBB, 0xBF, ...utf8.encode('\r\n#EXTM3U')]),
        isTrue);
    expect(PlaylistDnsRelay.startsLikeHls([0x47, 0x40, 0x00, 0x10]), isFalse);
    final out = PlaylistDnsRelay.rewritePlaylist(
        '#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,URI="../a/en.m3u8"\n\nv/1.m3u8\n',
        Uri.parse('https://h.test/x/y/master.m3u8?tok=1'),
        (u) => 'R[$u]');
    expect(
        out,
        '#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,URI="R[https://h.test/x/a/en.m3u8]"\n'
        '\nR[https://h.test/x/y/v/1.m3u8]\n');
  });

  group("mpv's TLS failed on the server (MpvTlsFallback, GitHub #28)", () {
    setUp(() => MpvTlsFallback.debugSupported = true);
    tearDown(MpvTlsFallback.debugReset);

    test(
        'a noted server: mpv opens through the relay, system DNS, bytes '
        'intact; AetherEngine and other servers open directly', () async {
      // Not a playlist DNS case: the relay serves only the TLS fallback.
      relay.debugUsed = false;
      final url = 'http://127.0.0.1:$port/live/u/p/1.ts';
      expect(await relay.urlFor(channel(url), url, mpv: true), url,
          reason: 'not noted yet');
      expect(MpvTlsFallback.note(Uri.parse(url), status: 200, what: 'One'),
          isTrue);
      final open = await relay.urlFor(channel(url), url, mpv: true);
      expect(open, startsWith('http://127.0.0.1:'));
      expect(open, isNot(url));
      expect(open, endsWith('/1.ts'));
      final (status, _, body) = await play(open);
      expect(status, 200);
      expect(body, ts);
      // AetherEngine does its own TLS (Apple's).
      expect(await relay.urlFor(channel(url), url), url);
      final other = 'http://localhost:$port/live/u/p/1.ts';
      expect(await relay.urlFor(channel(other), other, mpv: true), other);
    });

    test('Media Hub / recordings never go through it', () async {
      final url = 'http://127.0.0.1:$port/live/u/p/1.ts';
      MpvTlsFallback.note(Uri.parse(url), status: 200, what: 'One');
      expect(
          await relay.urlFor(channel(url, rawId: 'hublive_1'), url, mpv: true),
          url);
      expect(await relay.urlFor(channel(url, playlistId: ''), url, mpv: true),
          url);
    });
  });
}
