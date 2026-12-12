import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/archive_models.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/media_file_info.dart';
import 'package:nox_iptv/services/aether/hdr_streams.dart';
import 'package:nox_iptv/services/aether/player_engine.dart';
import 'package:nox_iptv/services/archive_service.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/constants.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Automatic engine on Apple 18+: AetherEngine only for DV / HDR full
/// screens (owner, 2026-12-12); the preview's mpv goes full screen as it
/// is otherwise.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    PlayerEngine.debugReset();
    HdrChannels.debugReset();
    AtmosTitles.debugReset();
  });
  tearDown(() {
    PlayerEngine.debugReset();
    HdrChannels.debugReset();
    AtmosTitles.debugReset();
  });

  Channel channel(
          {String id = 'p::1', String name = 'ESPN', MediaFileInfo? file}) =>
      Channel(
          id: id,
          rawId: id.split('::').last,
          playlistId: 'p',
          name: name,
          url: 'http://example.com/live/${id.hashCode}.ts',
          group: 'Sports',
          mediaFileInfo: file);

  const sdr = MpvVideoFacts(
      gamma: 'bt.1886', primaries: 'bt.709', codec: 'h264', height: 1080);
  const hdr10 = MpvVideoFacts(
      gamma: 'pq', primaries: 'bt.2020', codec: 'hevc', height: 2160);
  const hlg = MpvVideoFacts(
      gamma: 'hlg', primaries: 'bt.2020', codec: 'hevc', height: 2160);
  const dv = MpvVideoFacts(
      gamma: 'pq',
      primaries: 'bt.2020',
      dvProfile: 8,
      codec: 'hevc',
      height: 2160);

  group('mpv facts', () {
    test('read as SDR / HDR10 / HLG / Dolby Vision', () {
      expect(sdr.range, StreamRange.sdr);
      expect(hdr10.range, StreamRange.hdr10);
      expect(hlg.range, StreamRange.hlg);
      expect(dv.range, StreamRange.dolbyVision);
      expect(
          const MpvVideoFacts(colormatrix: 'dolbyvision', height: 2160).range,
          StreamRange.dolbyVision);
      // BT.2020 without a named curve: wide colour, AetherEngine's.
      expect(const MpvVideoFacts(primaries: 'bt.2020', height: 2160).range,
          StreamRange.hdr10);
      expect(const MpvVideoFacts().range, StreamRange.unknown);
    });

    test('Send log words', () {
      expect(sdr.describe(), 'SDR h264 1080p');
      expect(hdr10.describe(), 'HDR10 pq bt2020');
      expect(hlg.describe(), 'HLG hlg bt2020');
      expect(dv.describe(), 'Dolby Vision profile 8 pq bt2020');
    });
  });

  group('decision table', () {
    const ranges = {
      'SDR': StreamRange.sdr,
      'HDR10': StreamRange.hdr10,
      'HLG': StreamRange.hlg,
      'DV': StreamRange.dolbyVision,
    };

    for (final preview in [true, false]) {
      final place = preview ? 'preview' : 'direct';
      for (final r in ranges.entries) {
        test('Automatic · ${r.key} known before opening · $place', () {
          final d = PlayerEngine.decideWith(
              choice: PlayerEngineChoice.automatic,
              available: true,
              failedHere: false,
              fromPreview: preview,
              known: r.value,
              knownWhy: 'remembered HDR');
          if (r.value.isHdr) {
            expect(d.start, EngineStart.aether);
            expect(d.why, 'remembered HDR');
          } else {
            expect(
                d.start, preview ? EngineStart.keepPreview : EngineStart.mpv);
          }
        });

        test('Automatic · nothing known, mpv decodes ${r.key} · $place', () {
          final d = PlayerEngine.decideWith(
              choice: PlayerEngineChoice.automatic,
              available: true,
              failedHere: false,
              fromPreview: preview);
          // mpv first (the preview kept), watching what it decodes.
          expect(d.start, preview ? EngineStart.keepPreview : EngineStart.mpv);
          expect(d.watch, isTrue);
          expect(
              PlayerEngine.switchOnFactsWith(
                  choice: PlayerEngineChoice.automatic,
                  available: true,
                  failedHere: false,
                  range: r.value),
              r.value.isHdr);
        });

        test('AetherEngine chosen · ${r.key} · $place', () {
          final d = PlayerEngine.decideWith(
              choice: PlayerEngineChoice.aether,
              available: true,
              failedHere: false,
              fromPreview: preview,
              known: r.value);
          expect(d.start, EngineStart.aether);
          expect(
              PlayerEngine.switchOnFactsWith(
                  choice: PlayerEngineChoice.aether,
                  available: true,
                  failedHere: false,
                  range: r.value),
              isFalse,
              reason: 'already on AetherEngine, never a second switch');
        });

        test('mpv chosen · ${r.key} · $place', () {
          final d = PlayerEngine.decideWith(
              choice: PlayerEngineChoice.mpv,
              available: true,
              failedHere: false,
              fromPreview: preview,
              known: r.value);
          expect(d.start, preview ? EngineStart.keepPreview : EngineStart.mpv);
          expect(d.watch, isFalse);
          expect(
              PlayerEngine.switchOnFactsWith(
                  choice: PlayerEngineChoice.mpv,
                  available: true,
                  failedHere: false,
                  range: r.value),
              isFalse);
        });
      }
    }

    test('Automatic: a link AetherEngine failed on stays on mpv, HDR or not',
        () {
      final d = PlayerEngine.decideWith(
          choice: PlayerEngineChoice.automatic,
          available: true,
          failedHere: true,
          fromPreview: false,
          known: StreamRange.dolbyVision);
      expect(d.start, EngineStart.mpv);
      expect(
          PlayerEngine.switchOnFactsWith(
              choice: PlayerEngineChoice.automatic,
              available: true,
              failedHere: true,
              range: StreamRange.hdr10),
          isFalse);
    });

    test('no AetherEngine (computers, older systems): mpv whatever the choice',
        () {
      for (final choice in PlayerEngineChoice.values) {
        final d = PlayerEngine.decideWith(
            choice: choice,
            available: false,
            failedHere: false,
            fromPreview: true,
            known: StreamRange.dolbyVision);
        expect(d.start, EngineStart.keepPreview, reason: choice.id);
        expect(
            PlayerEngine.switchOnFactsWith(
                choice: choice,
                available: false,
                failedHere: false,
                range: StreamRange.hdr10),
            isFalse);
      }
    });
  });

  group('what is known before opening', () {
    test('the memory: earned by an HDR decode, lost by an SDR one, saved',
        () async {
      SharedPreferences.setMockInitialValues({});
      final storage = StorageService();
      await storage.init();
      HdrChannels.init(storage);
      PlayerEngine.debugSet(available: true);
      final espn = channel(id: 'p::espn4k', name: 'ESPN 4K');

      HdrChannels.record(espn.id, StreamRange.unknown); // still starting
      expect(PlayerEngine.decide(espn).aether, isFalse);

      HdrChannels.record(espn.id, hdr10.range);
      expect(storage.getHdrChannels(), {'p::espn4k'});
      final d = PlayerEngine.decide(espn, fromPreview: true);
      expect(d.start, EngineStart.aether);
      expect(d.why, 'remembered HDR');

      // Read back on the next start.
      HdrChannels.debugReset();
      HdrChannels.init(storage);
      expect(PlayerEngine.useAetherFor(espn), isTrue);

      // The provider switched it to an SDR feed.
      HdrChannels.record(espn.id, sdr.range);
      expect(storage.getHdrChannels(), isEmpty);
      expect(PlayerEngine.decide(espn, fromPreview: true).start,
          EngineStart.keepPreview);

      // AetherEngine's own reading counts too.
      HdrChannels.record(espn.id, rangeFromAether('dolbyVision'));
      expect(HdrChannels.contains(espn.id), isTrue);
      HdrChannels.record(espn.id, rangeFromAether('sdr'));
      expect(HdrChannels.contains(espn.id), isFalse);
    });

    test('the memory is device-only (never transferred or synced)', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = StorageService();
      await storage.init();
      HdrChannels.init(storage);
      HdrChannels.record('p::espn4k', StreamRange.hdr10);
      expect(
          storage.exportForTransfer().containsKey(AppConstants.keyHdrChannels),
          isFalse);
      expect(storage.exportForSync().containsKey(AppConstants.keyHdrChannels),
          isFalse);
      expect(storage.exportForBackup().containsKey(AppConstants.keyHdrChannels),
          isTrue);
    });

    test('Media Hub tags saying DV / HDR open on AetherEngine at once', () {
      PlayerEngine.debugSet(available: true);
      MediaFileInfo file(String title) => MediaFileInfo(
          source: 'Hub',
          option: ArchiveStreamOption(
              source: const ArchiveSource(
                  manifestUrl: 'https://addon.example/manifest.json',
                  name: 'Add-on'),
              stream: ArchiveStream(
                  url: 'https://media.example/f.mkv',
                  name: '4K',
                  title: title)));
      final dvFile =
          channel(id: 'hub::tt1', name: 'Film', file: file('2160p DV HEVC'));
      final d = PlayerEngine.decide(dvFile);
      expect(d.start, EngineStart.aether);
      expect(d.why, 'tags say Dolby Vision');
      expect(
          PlayerEngine.decide(channel(
                  id: 'hub::tt2', name: 'Film', file: file('2160p HDR10 HEVC')))
              .aether,
          isTrue);
      final sdrFile =
          channel(id: 'hub::tt3', name: 'Film', file: file('1080p H.264 SDR'));
      expect(PlayerEngine.decide(sdrFile).aether, isFalse);
      expect(PlayerEngine.decide(sdrFile).watch, isTrue);
    });

    test('a channel named HDR / HLG / Dolby Vision; a bare DV is not trusted',
        () {
      expect(rangeFromName('ESPN 4K HDR'), StreamRange.hdr10);
      expect(rangeFromName('US| TNT HDR10+'), StreamRange.hdr10);
      expect(rangeFromName('BBC One UHD HLG'), StreamRange.hlg);
      expect(rangeFromName('Film (Dolby Vision)'), StreamRange.dolbyVision);
      expect(rangeFromName('DV Sports'), StreamRange.unknown);
      expect(rangeFromName('Sky Sports Main Event UHD'), StreamRange.unknown);
      PlayerEngine.debugSet(available: true);
      expect(PlayerEngine.decide(channel(name: 'ESPN 4K HDR')).why,
          'name says HDR10');
    });
  });

  group('Atmos / TrueHD (owner: "Yes they should start with Aether")', () {
    MediaFileInfo file(String name, String title) => MediaFileInfo(
        source: 'Hub',
        option: ArchiveStreamOption(
            source: const ArchiveSource(
                manifestUrl: 'https://addon.example/manifest.json',
                name: 'Add-on'),
            stream: ArchiveStream(
                url: 'https://media.example/f.mkv', name: name, title: title)));

    test('the words', () {
      expect(atmosWordIn('Film 1080p WEB-DL DDP5.1 Atmos H.264'), 'Atmos');
      expect(atmosWordIn('DD+ Atmos 5.1'), 'Atmos');
      expect(atmosWordIn('Film.2024.1080p.BluRay.TrueHD.7.1.Atmos'), 'Atmos');
      expect(atmosWordIn('Film.1080p.WEB.DDPA5.1.H.264'), 'Atmos');
      expect(atmosWordIn('Film 1080p Remux TrueHD 7.1'), 'TrueHD');
      expect(atmosWordIn('Film 1080p TRUE-HD'), 'TrueHD');
      expect(atmosWordIn('Film 1080p DD5.1 AAC'), isNull);
      expect(atmosWordIn('Atmosphere Live'), isNull);
    });

    test('Media Hub tags saying Atmos / TrueHD open on AetherEngine at once',
        () {
      PlayerEngine.debugSet(available: true);
      final atmos = channel(
          id: 'hub::tt5',
          name: 'Film',
          file: file('1080p', 'WEB-DL DDP5.1 Atmos H.264'));
      final d = PlayerEngine.decide(atmos);
      expect(d.start, EngineStart.aether);
      expect(d.why, 'tags say Atmos');
      final d2 = PlayerEngine.decide(atmos, fromPreview: true);
      expect(d2.start, EngineStart.aether);
      final truehd = channel(
          id: 'hub::tt6',
          name: 'Film',
          file: file('1080p Remux', 'TrueHD 7.1'));
      expect(PlayerEngine.decide(truehd).why, 'tags say TrueHD');
      final plain =
          channel(id: 'hub::tt7', name: 'Film', file: file('1080p', 'DD5.1'));
      expect(PlayerEngine.decide(plain).aether, isFalse);
      // DV / HDR is named first when both are known.
      final both = channel(
          id: 'hub::tt8', name: 'Film', file: file('2160p', 'DV HEVC Atmos'));
      expect(PlayerEngine.decide(both).why, 'tags say Dolby Vision');
    });

    test('a live channel only by its name; mpv and AetherEngine choices', () {
      PlayerEngine.debugSet(available: true);
      final c = channel(id: 'p::sky', name: 'Sky Cinema Atmos');
      expect(PlayerEngine.decide(c).why, 'name says Atmos');
      PlayerEngine.choice = PlayerEngineChoice.mpv;
      expect(PlayerEngine.decide(c).aether, isFalse);
      PlayerEngine.choice = PlayerEngineChoice.aether;
      expect(PlayerEngine.decide(channel(id: 'p::x', name: 'ESPN')).aether,
          isTrue);
    });

    test('Atmos only counts before opening: no switch after mpv decodes', () {
      for (final range in StreamRange.values) {
        // switchOnFacts looks at the picture only.
        expect(
            PlayerEngine.switchOnFactsWith(
                choice: PlayerEngineChoice.automatic,
                available: true,
                failedHere: false,
                range: range),
            range.isHdr);
      }
      expect(
          PlayerEngine.decideWith(
                  choice: PlayerEngineChoice.automatic,
                  available: true,
                  failedHere: false,
                  fromPreview: true,
                  knownAtmos: true,
                  knownWhy: 'tags say Atmos')
              .start,
          EngineStart.aether);
    });

    test(
        'the memory: learned (AetherEngine Atmos tracks, mpv TrueHD), saved,'
        ' device-only', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = StorageService();
      await storage.init();
      AtmosTitles.init(storage);
      PlayerEngine.debugSet(available: true);
      final film = channel(id: 'xt_vod_9', name: 'Film');
      expect(PlayerEngine.decide(film).aether, isFalse);
      AtmosTitles.record(film.id);
      expect(storage.getAtmosTitles(), {'xt_vod_9'});
      expect(PlayerEngine.decide(film).why, 'remembered Atmos / TrueHD');
      AtmosTitles.debugReset();
      AtmosTitles.init(storage);
      expect(PlayerEngine.decide(film).aether, isTrue);
      expect(
          storage.exportForTransfer().containsKey(AppConstants.keyAtmosTitles),
          isFalse);
      expect(storage.exportForSync().containsKey(AppConstants.keyAtmosTitles),
          isFalse);
    });
  });

  group('mpv could not open it (LOG-WZJQCV)', () {
    test('Automatic: full screen goes to AetherEngine, preview or not', () {
      for (final preview in [true, false]) {
        final d = PlayerEngine.decideWith(
            choice: PlayerEngineChoice.automatic,
            available: true,
            failedHere: false,
            mpvFailedHere: true,
            fromPreview: preview);
        expect(d.start, EngineStart.aether, reason: 'preview $preview');
        expect(d.why, 'mpv could not open it this run');
      }
    });

    test('both failed: mpv (nothing better); mpv chosen: mpv', () {
      expect(
          PlayerEngine.decideWith(
                  choice: PlayerEngineChoice.automatic,
                  available: true,
                  failedHere: true,
                  mpvFailedHere: true,
                  fromPreview: true)
              .start,
          EngineStart.keepPreview);
      expect(
          PlayerEngine.decideWith(
                  choice: PlayerEngineChoice.mpv,
                  available: true,
                  failedHere: false,
                  mpvFailedHere: true,
                  fromPreview: false)
              .start,
          EngineStart.mpv);
      expect(
          PlayerEngine.decideWith(
                  choice: PlayerEngineChoice.automatic,
                  available: false,
                  failedHere: false,
                  mpvFailedHere: true,
                  fromPreview: false)
              .start,
          EngineStart.mpv);
    });

    test('noteMpvFailed: remembered for that link, announced once', () async {
      PlayerEngine.debugSet(available: true);
      final c = channel(id: 'p::trex', name: '24/7 BEWITCHED');
      final heard = <String>[];
      final sub = PlayerEngine.mpvFailures.listen(heard.add);
      addTearDown(sub.cancel);
      expect(PlayerEngine.useAetherFor(c), isFalse);
      PlayerEngine.noteMpvFailed(c);
      PlayerEngine.noteMpvFailed(c);
      await Future<void>.delayed(Duration.zero);
      expect(heard, hasLength(1));
      expect(PlayerEngine.isKeyOf(c, heard.single), isTrue);
      expect(PlayerEngine.useAetherFor(c), isTrue);
      expect(
          PlayerEngine.decide(c, fromPreview: true).start, EngineStart.aether);
      expect(PlayerEngine.useAetherFor(channel(id: 'p::other', name: 'Other')),
          isFalse);
    });
  });

  test('live cushion on AetherEngine: never under 4 s, Gradual 8 s, max 45',
      () {
    expect(PlayerEngine.liveCushionSeconds(0), 4);
    expect(PlayerEngine.liveCushionSeconds(2000), 4);
    expect(PlayerEngine.liveCushionSeconds(10000), 10);
    expect(PlayerEngine.liveCushionSeconds(-1), 8);
    expect(PlayerEngine.liveCushionSeconds(120000), 45);
  });
}
