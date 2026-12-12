import 'dart:io' show SocketException;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nox_iptv/services/stream_open_check.dart';

/// LOG-NSNXPY (iPhone, 2026-11-29): every channel "Failed to open" in 2.5 s
/// and Send log never said what the provider answered. After an mpv open
/// failure the app asks the provider once itself and logs the answer.
void main() {
  late List<http.BaseRequest> requests;

  void answer(http.Response Function(http.Request r) reply) {
    StreamOpenCheck.clientFactory = () => MockClient((r) async {
          requests.add(r);
          return reply(r);
        });
  }

  setUp(() {
    requests = [];
    StreamOpenCheck.resetForTest();
  });
  tearDown(() => StreamOpenCheck.clientFactory = http.Client.new);

  final uri = Uri.parse('http://panel.example:8080/live/u/p/101.ts');

  test('a "max connections" refusal is named as the connection limit',
      () async {
    answer((_) => http.Response('Max connections reached', 403,
        reasonPhrase: 'Forbidden', headers: {'content-type': 'text/plain'}));
    final a = await StreamOpenCheck.ask(uri, const {});
    expect(a.refused, isTrue);
    expect(a.connectionLimit, isTrue);
    expect(a.logText, contains('HTTP 403 Forbidden'));
    expect(a.logText, contains('"Max connections reached"'));
    expect(a.logText, contains('refused: connection limit'));
    expect(a.viewerMessage, contains('too many connections'));
  });

  test('509 / 458 / 429 are a connection limit with no text', () async {
    for (final code in [509, 458, 429]) {
      answer((_) => http.Response('', code));
      final a = await StreamOpenCheck.ask(uri, const {});
      expect(a.connectionLimit, isTrue, reason: '$code');
    }
  });

  test('another refusal gives its code and the likely reasons', () async {
    answer((_) => http.Response(
        '<html><head><style>h1{color:red}</style></head>'
        '<body><h1>Unauthorized</h1></body></html>',
        401,
        reasonPhrase: 'Unauthorized',
        headers: {'content-type': 'text/html; charset=utf-8'}));
    final a = await StreamOpenCheck.ask(uri, const {});
    expect(a.connectionLimit, isFalse);
    expect(a.note, 'Unauthorized');
    expect(a.contentType, 'text/html');
    expect(a.logText, contains('refused by the provider'));
    expect(a.viewerMessage, contains('HTTP 401'));
    expect(a.viewerMessage, contains('another device'));
  });

  test("404 / 410: the provider doesn't have the channel, not an account issue",
      () async {
    for (final code in [404, 410]) {
      answer((_) => http.Response('Stream not found', code,
          headers: {'content-type': 'text/plain'}));
      final a = await StreamOpenCheck.ask(uri, const {});
      expect(a.gone, isTrue, reason: '$code');
      expect(a.logText,
          contains("refused: the provider doesn't have this stream"));
      expect(a.viewerMessage, contains("doesn't have this channel any more"));
      expect(a.viewerMessage, contains('HTTP $code'));
      expect(a.viewerMessage, isNot(contains('another device')));
    }
    // A 404 whose text names the connection limit stays a connection limit.
    answer((_) => http.Response('Max connections reached', 404));
    final a = await StreamOpenCheck.ask(uri, const {});
    expect(a.gone, isFalse);
    expect(a.viewerMessage, contains('too many connections'));
  });

  test('a stream the provider does send: not a refusal, nothing on screen',
      () async {
    answer((_) => http.Response('G' * 2000, 200,
        headers: {'content-type': 'video/mp2t'}));
    final a = await StreamOpenCheck.ask(uri, const {});
    expect(a.refused, isFalse);
    expect(a.note, isNull, reason: 'a 200 body is never read');
    expect(a.viewerMessage, isNull);
    expect(a.logText, contains('HTTP 200, video/mp2t'));
    expect(a.logText, contains('the provider sends this stream'));
  });

  test('no answer at all says why', () async {
    StreamOpenCheck.clientFactory = () => MockClient(
        (_) async => throw const SocketException('Connection refused'));
    final a = await StreamOpenCheck.ask(uri, const {});
    expect(a.status, isNull);
    expect(a.refused, isFalse);
    expect(a.logText, startsWith('no answer (network: '));
    expect(a.viewerMessage, isNull);
  });

  test("Tuliprox's fallback reason goes in the line", () async {
    answer((_) => http.Response('', 503,
        headers: {'x-tuliprox-fallback': 'user_connections_exhausted'}));
    final a = await StreamOpenCheck.ask(uri, const {});
    expect(a.logText, contains('Tuliprox: user_connections_exhausted'));
  });

  test(
      'asks with the headers mpv sent: its user agent unless the channel '
      'names one', () async {
    answer((_) => http.Response('', 403));
    final player = Object();
    StreamOpenCheck.noteOpened(
        player, uri.toString(), const {'Referer': 'x'}, 'mpv-agent');
    await StreamOpenCheck.afterFailedOpen(player, 'mini');
    expect(requests.single.headers['User-Agent'], 'mpv-agent');
    expect(requests.single.headers['Referer'], 'x');

    final other = Object();
    StreamOpenCheck.noteOpened(
        other, '$uri?b', const {'user-agent': 'Own'}, 'mpv-agent');
    await StreamOpenCheck.afterFailedOpen(other, 'mini');
    // (The request's header map ignores case: one User-Agent, the channel's.)
    expect(requests.last.headers['User-Agent'], 'Own');
  });

  test(
      'once a minute per address; the message lasts through reconnects of '
      'the same address', () async {
    answer((_) => http.Response('', 509));
    final player = Object();
    StreamOpenCheck.noteOpened(player, uri.toString(), const {}, 'ua');
    expect(StreamOpenCheck.viewerMessageFor(player), isNull);
    expect(await StreamOpenCheck.afterFailedOpen(player, 'full'), isNotNull);
    expect(StreamOpenCheck.viewerMessageFor(player),
        contains('too many connections'));

    // The reconnect reopens the same address and fails again.
    StreamOpenCheck.noteOpened(player, uri.toString(), const {}, 'ua');
    expect(await StreamOpenCheck.afterFailedOpen(player, 'full'), isNull,
        reason: 'asked less than a minute ago');
    expect(requests, hasLength(1));
    expect(StreamOpenCheck.viewerMessageFor(player),
        contains('too many connections'));

    // Another channel on that player: the old answer no longer applies.
    StreamOpenCheck.noteOpened(player, '$uri?other', const {}, 'ua');
    expect(StreamOpenCheck.viewerMessageFor(player), isNull);
  });

  test('files and recordings are never asked about', () async {
    answer((_) => http.Response('', 403));
    final player = Object();
    StreamOpenCheck.noteOpened(player, '/data/rec/show.ts', const {}, 'ua');
    expect(await StreamOpenCheck.afterFailedOpen(player, 'full'), isNull);
    expect(requests, isEmpty);
  });

  test('the refusal text is one short line', () {
    expect(StreamOpenCheck.noteOf('  <p>Line\r\n one</p>\t two  '),
        'Line one two');
    expect(StreamOpenCheck.noteOf('<script>var a = 1;</script>  '), isNull);
    final long = StreamOpenCheck.noteOf('x' * 500)!;
    expect(long.length, 123);
    expect(long, endsWith('...'));
  });

  group('first part of an HLS playlist (LOG-WZJQCV)', () {
    final hls = Uri.parse('https://panel.example/live/u/p/101.m3u8');

    test('a redirect, then a segment on another host that refuses', () async {
      answer((r) {
        if (r.url.path.endsWith('101.m3u8')) {
          return http.Response('', 302,
              headers: {'location': 'http://edge.example/hls/101/index.m3u8'});
        }
        if (r.url.path.endsWith('index.m3u8')) {
          return http.Response(
              '#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4.0,\n'
              'http://cdn.example/seg/1.ts\n',
              200,
              headers: {'content-type': 'application/x-mpegurl'});
        }
        return http.Response('Max connections reached', 458);
      });
      final part = await StreamOpenCheck.firstPartOf(
          hls, const {'User-Agent': 'TiviMate'});
      expect(
          part,
          startsWith('segment, http, another host, after a redirect '
              'to another host: HTTP 458'));
      expect(part, contains('connection limit'));
      expect(part, isNot(contains('example')));
      // The headers go with every request.
      expect(
          requests.every((r) => r.headers['User-Agent'] == 'TiviMate'), isTrue);
    });

    test('a relative variant on the same host that answers', () async {
      answer((r) {
        if (r.url.path.endsWith('101.m3u8')) {
          return http.Response(
              '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nlow/index.m3u8\n', 200,
              headers: {'content-type': 'application/vnd.apple.mpegurl'});
        }
        return http.Response('#EXTM3U', 200,
            headers: {'content-type': 'application/x-mpegurl'});
      });
      final part = await StreamOpenCheck.firstPartOf(hls, const {});
      expect(part, startsWith('variant playlist, https, same host: HTTP 200'));
      expect(requests.last.url.path, '/live/u/p/low/index.m3u8');
    });

    test('a playlist with no link', () async {
      answer((r) => http.Response('#EXTM3U\n', 200));
      expect(await StreamOpenCheck.firstPartOf(hls, const {}),
          'no link in the playlist');
    });
  });
}
