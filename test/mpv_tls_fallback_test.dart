import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/services/desktop_stream_setup.dart';
import 'package:nox_iptv/services/mpv_tls_fallback.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/constants.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// GitHub #28 (iPhone, LOG-WZJQCV): mpv's own TLS (mbedTLS 3.4.1 in
/// media_kit's Apple libmpv, no TLS 1.3) can't reach a provider's https
/// server that the app and AetherEngine reach: its streams go through the
/// app's relay, where Dart does the TLS.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    MpvTlsFallback.debugReset();
    MpvTlsFallback.debugSupported = true;
  });
  tearDown(MpvTlsFallback.debugReset);

  test("ffmpeg's TLS lines, from the logs and the PC's libmpv", () {
    expect(
        MpvTlsFallback.isTlsTrouble(
            'ffmpeg', 'tls: mbedtls_ssl_handshake returned -0x4e'),
        isTrue);
    expect(
        MpvTlsFallback.isTlsTrouble(
            'ffmpeg', 'tls: A fatal alert message was received from the peer'),
        isTrue);
    expect(
        MpvTlsFallback.isTlsTrouble(
            'ffmpeg', 'tcp: ffurl_read returned 0xffffffc4'),
        isFalse);
    expect(
        MpvTlsFallback.isTlsTrouble(
            'ffmpeg/demuxer', 'hls: Error when loading first segment'),
        isFalse);
    expect(MpvTlsFallback.isTlsTrouble('stream', 'tls: x'), isFalse);
  });

  test('a server is noted only when the provider answers the app', () {
    final uri = Uri.parse('https://provider.example/live/u/p/1.m3u8');
    expect(MpvTlsFallback.note(uri, status: 458, what: 'One'), isFalse,
        reason: 'a refusal: mpv would be refused too');
    expect(MpvTlsFallback.note(uri, status: null, what: 'One'), isFalse);
    expect(MpvTlsFallback.covers(uri), isFalse);
    var bumps = 0;
    void bump() => bumps++;
    MpvTlsFallback.added.addListener(bump);
    addTearDown(() => MpvTlsFallback.added.removeListener(bump));
    expect(MpvTlsFallback.note(uri, status: 200, what: 'One'), isTrue);
    expect(MpvTlsFallback.note(uri, status: 200, what: 'One'), isFalse,
        reason: 'once');
    expect(bumps, 1);
    // By host: its http address (redirected to https) and other paths too.
    expect(
        MpvTlsFallback.covers(
            Uri.parse('http://PROVIDER.example:8080/live/u/p/2.ts')),
        isTrue);
    expect(
        MpvTlsFallback.covers(Uri.parse('https://other.example/x')), isFalse);
  });

  test('not where mpv does its TLS another way (Android, Linux)', () {
    MpvTlsFallback.debugSupported = false;
    final uri = Uri.parse('https://provider.example/live/1.m3u8');
    expect(MpvTlsFallback.note(uri, status: 200, what: 'One'), isFalse);
    expect(MpvTlsFallback.covers(uri), isFalse);
  });

  test('remembered on this device, never synced or transferred', () async {
    SharedPreferences.setMockInitialValues({});
    final storage = StorageService();
    await storage.init();
    MpvTlsFallback.init(storage);
    MpvTlsFallback.note(Uri.parse('https://provider.example/1.m3u8'),
        status: 200, what: 'One');
    expect(storage.getMpvTlsHosts(), {'provider.example'});
    MpvTlsFallback.debugReset();
    MpvTlsFallback.debugSupported = true;
    MpvTlsFallback.init(storage);
    expect(MpvTlsFallback.covers(Uri.parse('https://provider.example/2.ts')),
        isTrue);
    expect(storage.exportForTransfer().containsKey(AppConstants.keyMpvTlsHosts),
        isFalse);
    expect(storage.exportForSync().containsKey(AppConstants.keyMpvTlsHosts),
        isFalse);
  });

  group('after mpv failed to open a link its provider answers', () {
    test('https, not yet through the relay: the relay first', () {
      expect(
          mpvFailureStep(
              tlsSupported: true,
              https: true,
              tlsLogged: false,
              viaRelay: false),
          MpvFailureStep.relay);
    });

    test('an http link whose redirect failed in TLS: the relay first', () {
      expect(
          mpvFailureStep(
              tlsSupported: true,
              https: false,
              tlsLogged: true,
              viaRelay: false),
          MpvFailureStep.relay);
    });

    test('the relay failed too: AetherEngine (the reverse rule)', () {
      expect(
          mpvFailureStep(
              tlsSupported: true, https: true, tlsLogged: true, viaRelay: true),
          MpvFailureStep.aether);
    });

    test('plain http, no TLS trouble: AetherEngine', () {
      expect(
          mpvFailureStep(
              tlsSupported: true,
              https: false,
              tlsLogged: false,
              viaRelay: false),
          MpvFailureStep.aether);
    });

    test('Linux / Android: AetherEngine rule only', () {
      expect(
          mpvFailureStep(
              tlsSupported: false,
              https: true,
              tlsLogged: true,
              viaRelay: false),
          MpvFailureStep.aether);
    });
  });
}
