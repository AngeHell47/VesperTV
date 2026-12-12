import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/services/aether/aether_player.dart';
import 'package:nox_iptv/services/aether/aether_timeshift.dart';
import 'package:nox_iptv/services/aether/hdr_streams.dart';
import 'package:nox_iptv/services/aether/player_engine.dart';
import 'package:nox_iptv/services/desktop_timeshift.dart';

/// Which engine plays full screen on Apple 18+ (dev-notes/aether-engine.md).
void main() {
  setUp(() {
    PlayerEngine.debugReset();
    HdrChannels.debugReset();
  });
  tearDown(() {
    PlayerEngine.debugReset();
    HdrChannels.debugReset();
  });

  Channel channel(String url) => Channel(
      id: 'p::1',
      rawId: '1',
      playlistId: 'p',
      name: 'Test',
      url: url,
      group: 'Group');

  test('the choice is read back from its saved id, Automatic otherwise', () {
    expect(PlayerEngineChoice.parse('auto'), PlayerEngineChoice.automatic);
    expect(PlayerEngineChoice.parse('aether'), PlayerEngineChoice.aether);
    expect(PlayerEngineChoice.parse('mpv'), PlayerEngineChoice.mpv);
    expect(PlayerEngineChoice.parse(null), PlayerEngineChoice.automatic);
    expect(PlayerEngineChoice.parse('vlc'), PlayerEngineChoice.automatic);
  });

  test('no AetherEngine in the build or on this system: mpv', () {
    final c = channel('http://example.com/live/1.ts');
    expect(PlayerEngine.useAetherFor(c), isFalse);
    expect(PlayerEngine.newAetherPlayer(c), isNull);
  });

  test(
      'AetherEngine here: Automatic uses it for a known HDR stream, '
      'AetherEngine always, mpv never', () {
    PlayerEngine.debugSet(available: true);
    final c = channel('http://example.com/live/1.ts');
    // Automatic: nothing known about the stream yet = mpv first.
    expect(PlayerEngine.useAetherFor(c), isFalse);
    HdrChannels.record(c.id, StreamRange.hdr10);
    expect(PlayerEngine.useAetherFor(c), isTrue);
    PlayerEngine.choice = PlayerEngineChoice.aether;
    expect(PlayerEngine.useAetherFor(c), isTrue);
    PlayerEngine.choice = PlayerEngineChoice.mpv;
    expect(PlayerEngine.useAetherFor(c), isFalse);
  });

  test('Automatic: a link that failed goes to mpv for the rest of the run', () {
    PlayerEngine.debugSet(available: true);
    final failed = channel('http://example.com/movie.avi');
    final other = channel('http://example.com/movie.mkv');
    // Both known HDR (same id): only the failed link goes to mpv.
    HdrChannels.record(failed.id, StreamRange.dolbyVision);
    const decoderTrouble =
        AetherFailure(kind: 'nativeItemFailed', message: 'refused');
    expect(PlayerEngine.shouldFallBack(decoderTrouble), isTrue);
    PlayerEngine.noteFailed(failed);
    expect(PlayerEngine.useAetherFor(failed), isFalse);
    expect(PlayerEngine.useAetherFor(other), isTrue);
    // AetherEngine only: no switch, the link stays on it.
    PlayerEngine.choice = PlayerEngineChoice.aether;
    expect(PlayerEngine.shouldFallBack(decoderTrouble), isFalse);
    expect(PlayerEngine.useAetherFor(failed), isTrue);
  });

  test('a provider refusal never goes to mpv (it would refuse mpv too)', () {
    PlayerEngine.debugSet(available: true);
    for (final kind in [
      'sourceRefused',
      'sourceRateLimited',
      'sourceCertificateRejected'
    ]) {
      expect(
          PlayerEngine.shouldFallBack(
              AetherFailure(kind: kind, message: 'no', code: 403)),
          isFalse,
          reason: kind);
    }
  });

  group('live pause & rewind on AetherEngine', () {
    test("what the engine keeps reads as mpv's cache state", () {
      final json = AetherTimeshiftMpv.cacheState(const AetherLiveRange(
        start: Duration(seconds: 10),
        end: Duration(seconds: 1790),
        edge: Duration(seconds: 1795),
        behind: Duration(seconds: 5),
      ));
      final kept = MpvKeptRange.parse(json,
          position: const Duration(seconds: 1790),
          window: const Duration(minutes: 30))!;
      expect(kept.start, const Duration(seconds: 10));
      expect(kept.seekEnd, const Duration(seconds: 1790));
      expect(kept.newest, const Duration(seconds: 1795));
      expect(kept.inSync, isTrue);
      expect(kept.behind, const Duration(seconds: 5));
      expect(kept.fileBytes, isNull);
    });

    test('nothing kept yet: no range', () {
      expect(AetherTimeshiftMpv.cacheState(null), '{}');
      expect(
          AetherTimeshiftMpv.cacheState(
              const AetherLiveRange(edge: Duration(seconds: 3))),
          '{}');
      expect(
          MpvKeptRange.parse('{}',
              position: Duration.zero, window: const Duration(minutes: 30)),
          isNull);
    });

    test('the newest moment is never before the newest seek point', () {
      final json = AetherTimeshiftMpv.cacheState(const AetherLiveRange(
          start: Duration(seconds: 1), end: Duration(seconds: 60)));
      final kept = MpvKeptRange.parse(json,
          position: const Duration(seconds: 30),
          window: const Duration(minutes: 30))!;
      expect(kept.newest, const Duration(seconds: 60));
      expect(kept.behind, const Duration(seconds: 30));
    });
  });
}
