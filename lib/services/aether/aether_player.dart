// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../rebuffer_count.dart';

/// The AetherEngine player on iOS / tvOS 18+ (third_party/vesper_aether,
/// dev-notes/aether-engine.md) as a media_kit [PlatformPlayer]: a
/// `Player(platformPlayer: AetherPlayer())` takes the same calls and gives
/// the same `state` / `stream` as an mpv player, so the full-screen player
/// keeps its code. What only mpv has (properties, its log, the texture
/// `VideoController`) is skipped for these players ([isAetherPlayer]); the
/// picture shows through [AetherVideo]'s hole instead.
class AetherPlayer extends PlatformPlayer {
  AetherPlayer({this.tag = 'full screen'})
      : id = _nextId++,
        super(configuration: const PlayerConfiguration()) {
    AetherChannel._players[id] = this;
    created = AetherChannel.create(id);
    completer.complete();
  }

  static int _nextId = 1;

  /// The native player's number (the channel's `id`).
  final int id;

  /// For Send log: which place plays.
  final String tag;

  /// True once the native engine started (false: it couldn't, see Send log).
  late final Future<bool> created;

  /// The picture's facts (size, HDR / Dolby Vision, codec, decoder...).
  final info = ValueNotifier<AetherVideoInfo?>(null);

  /// The engine's 1 Hz network / buffer snapshot, null until the first.
  final telemetry = ValueNotifier<AetherTelemetry?>(null);

  /// Live with pause & rewind: what the engine keeps (null: not live / not
  /// yet / no window).
  final liveRange = ValueNotifier<AetherLiveRange?>(null);

  /// The picture of this open is on screen.
  final firstFrame = ValueNotifier<bool>(false);

  final _failures = StreamController<AetherFailure>.broadcast();

  /// An open that failed, or a session that died later (not a cancelled open).
  Stream<AetherFailure> get failures => _failures.stream;

  AetherFailure? lastFailure;

  /// The engine's playback phase (`loading`, `playing`, `rebuffering`,
  /// `stalled(reconnecting: true)`...).
  String phase = 'idle';

  /// The Data pool's Rebuffers (GitHub #32), by the same rules as mpv's
  /// ([MpvRebuffers]), fed from the engine's phases ([_feedRebuffers]).
  /// `openDesktopStream` attaches it to the media_kit Player
  /// ([RebufferCount.attach]) after [beginRebuffers].
  final rebuffers = RebufferCount();
  String? _rebufferKey;
  // What [rebuffers] was last told; starts as a new RebufferCount is (a
  // first `seeking: no` would start a seek's 2 s grace at the open).
  bool _rbPaused = false, _rbSeeking = false, _rbIdle = true, _rbWait = false;

  /// Before opening [key] (a channel / file id): another key counts from 0,
  /// the same one (a reconnect, a reopen) carries on.
  void beginRebuffers(String key) {
    if (key == _rebufferKey) return;
    _rebufferKey = key;
    rebuffers.reset();
  }

  /// The engine's phase as mpv's properties: `playing` = frames shown
  /// (core-idle no), `rebuffering` / `stalled(...)` = paused-for-cache,
  /// `seeking`. Only changes are passed on (a seek's 2 s grace starts at each
  /// `seeking` call).
  void _feedRebuffers() {
    final paused = !state.playing;
    final seeking = phase == 'seeking';
    final idle = phase != 'playing';
    final wait = phase == 'rebuffering' || phase.startsWith('stalled');
    if (paused != _rbPaused) rebuffers.paused(_rbPaused = paused);
    if (seeking != _rbSeeking) rebuffers.seeking(_rbSeeking = seeking);
    if (idle != _rbIdle) rebuffers.idle(_rbIdle = idle);
    if (wait != _rbWait) rebuffers.cacheWait(_rbWait = wait);
  }

  bool disposed = false;
  int _openGen = 0;
  final _closed = Completer<void>();

  /// Done once the native player let go of its stream (after [dispose]):
  /// the next player on a one-connection account opens after it.
  Future<void> get closed => _closed.future;
  String? _url;

  /// The open's link, for Send log only.
  String? get url => _url;

  Future<Object?> _call(String method, [Map<String, Object?>? args]) =>
      AetherChannel.invoke(method, {'id': id, ...?args});

  // ------------------------------------------------------------ playback

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    if (disposed) return;
    final media = switch (playable) {
      Media m => m,
      Playlist p when p.medias.isNotEmpty =>
        p.medias[p.index.clamp(0, p.medias.length - 1)],
      _ => null,
    };
    if (media == null) return;
    final gen = ++_openGen;
    _url = media.uri;
    lastFailure = null;
    firstFrame.value = false;
    info.value = null;
    telemetry.value = null;
    liveRange.value = null;
    phase = 'loading';
    state = PlayerState(
      playlist: Playlist([media]),
      volume: state.volume,
      rate: state.rate,
      buffering: true,
      playing: play,
    );
    _emitAll();
    _feedRebuffers();
    final extras = media.extras?['aether'];
    final options = extras is Map ? extras : const {};
    if (!await created) {
      _fail(
          gen,
          const AetherFailure(
              kind: 'engineDidNotStart',
              message: 'The AetherEngine player did not start'));
      return;
    }
    final Object? answer;
    try {
      answer = await _call('open', {
        'url': media.uri,
        'headers': media.httpHeaders ?? const <String, String>{},
        'start':
            media.start == null ? null : media.start!.inMilliseconds / 1000.0,
        'live': options['live'] == true,
        'dvr': (options['dvrSeconds'] as num?)?.toDouble(),
        'liveCushion': (options['liveCushionSeconds'] as num?)?.toDouble(),
        'autoplay': play,
        'audioLanguages': options['audioLanguages'] ?? const <String>[],
        'audioDelay': (options['audioDelaySeconds'] as num?)?.toDouble(),
      });
    } catch (e) {
      _fail(gen, AetherFailure(kind: 'channel', message: '$e'));
      return;
    }
    if (gen != _openGen || disposed) return;
    final map = answer is Map ? answer : const {};
    if (map['ok'] == true) return;
    if (map['cancelled'] == true) return;
    _fail(gen, AetherFailure.fromMap(map));
  }

  void _fail(int gen, AetherFailure failure) {
    if (gen != _openGen || disposed) return;
    lastFailure = failure;
    debugPrint('Aether[$tag]: open failed: ${failure.describe()}');
    state = state.copyWith(buffering: false, playing: false);
    bufferingController.add(false);
    playingController.add(false);
    _feedRebuffers();
    errorController.add(failure.message);
    _failures.add(failure);
  }

  @override
  Future<void> stop() async {
    ++_openGen;
    state = PlayerState(volume: state.volume, rate: state.rate);
    phase = 'idle';
    _emitAll();
    _feedRebuffers();
    firstFrame.value = false;
    info.value = null;
    liveRange.value = null;
    await _call('stop');
  }

  @override
  Future<void> play() async {
    if (!state.playing) {
      state = state.copyWith(playing: true);
      playingController.add(true);
      _feedRebuffers();
    }
    await _call('play');
  }

  @override
  Future<void> pause() async {
    if (state.playing) {
      state = state.copyWith(playing: false);
      playingController.add(false);
      _feedRebuffers();
    }
    await _call('pause');
  }

  @override
  Future<void> playOrPause() => state.playing ? pause() : play();

  @override
  Future<void> seek(Duration duration) async {
    final to = duration.isNegative ? Duration.zero : duration;
    state = state.copyWith(position: to);
    positionController.add(to);
    await _call('seek', {'seconds': to.inMilliseconds / 1000.0});
  }

  /// Live: the newest moment the engine can play.
  Future<void> seekToLiveEdge() => _call('liveEdge');

  @override
  Future<void> setVolume(double volume) async {
    final v = volume.clamp(0.0, 100.0);
    state = state.copyWith(volume: v);
    volumeController.add(v);
    await _call('volume', {'volume': v / 100.0});
  }

  @override
  Future<void> setRate(double rate) async {
    state = state.copyWith(rate: rate);
    rateController.add(rate);
    await _call('rate', {'rate': rate});
  }

  /// Lip sync: positive plays the sound later (at most 2 s either way).
  Future<void> setAudioDelay(Duration delay) =>
      _call('audioDelay', {'seconds': delay.inMilliseconds / 1000.0});

  @override
  Future<void> setAudioTrack(AudioTrack track) async {
    final index = int.tryParse(track.id);
    if (index == null) return;
    state = state.copyWith(track: state.track.copyWith(audio: track));
    trackController.add(state.track);
    await _call('audioTrack', {'index': index});
  }

  @override
  Future<void> setSubtitleTrack(SubtitleTrack track) async {
    if (track.id == 'auto') return;
    final index = track.id == 'no' ? -1 : int.tryParse(track.id);
    if (index == null) return;
    state = state.copyWith(track: state.track.copyWith(subtitle: track));
    trackController.add(state.track);
    if (index < 0) {
      state = state.copyWith(subtitle: const ['', '']);
      subtitleController.add(state.subtitle);
    }
    await _call('subtitleTrack', {'index': index});
  }

  /// The engine has one picture: video on / off (the iPhone's background
  /// switch) is the engine's own business.
  @override
  Future<void> setVideoTrack(VideoTrack track) async {
    state = state.copyWith(track: state.track.copyWith(video: track));
  }

  @override
  Future<void> setPitch(double pitch) async {}

  @override
  Future<void> setShuffle(bool shuffle) async {}

  @override
  Future<void> setPlaylistMode(PlaylistMode playlistMode) async {}

  @override
  Future<void> setAudioDevice(AudioDevice audioDevice) async {}

  @override
  Future<void> add(Media media) async {}

  @override
  Future<void> remove(int index) async {}

  @override
  Future<void> next() async {}

  @override
  Future<void> previous() async {}

  @override
  Future<void> jump(int index) async {}

  @override
  Future<void> move(int from, int to) async {}

  @override
  Future<Uint8List?> screenshot(
          {String? format = 'image/jpeg',
          bool includeLibassSubtitles = false}) async =>
      null;

  /// mpv's handle: there is none. Never completes, so media_kit_video's
  /// texture controller (which waits for it first) stays idle instead of
  /// failing.
  @override
  Future<int> get handle => Completer<int>().future;

  @override
  Future<void> dispose() async {
    if (disposed) return;
    disposed = true;
    ++_openGen;
    AetherChannel._players.remove(id);
    unawaited(_failures.close());
    try {
      await AetherChannel.invoke('dispose', {'id': id});
    } catch (_) {}
    if (!_closed.isCompleted) _closed.complete();
    info.dispose();
    telemetry.dispose();
    liveRange.dispose();
    firstFrame.dispose();
    await super.dispose();
  }

  void _emitAll() {
    playlistController.add(state.playlist);
    playingController.add(state.playing);
    completedController.add(state.completed);
    positionController.add(state.position);
    durationController.add(state.duration);
    bufferingController.add(state.buffering);
    bufferController.add(state.buffer);
    tracksController.add(state.tracks);
    trackController.add(state.track);
    subtitleController.add(state.subtitle);
  }

  // -------------------------------------------------------------- events

  void _onEvent(Map<Object?, Object?> e) {
    if (disposed) return;
    switch (e['type']) {
      case 'state':
        _onState('${e['state']}', '${e['phase']}');
      case 'time':
        _onTime(e);
      case 'tracks':
        _onTracks(e);
      case 'video':
        _onVideo(e);
      case 'telemetry':
        telemetry.value = _withDownloadRate(AetherTelemetry.fromMap(e));
      case 'firstFrame':
        firstFrame.value = true;
      case 'sub':
        final lines = [
          for (final l in (e['lines'] as List? ?? const [])) '$l',
        ];
        state =
            state.copyWith(subtitle: lines.isEmpty ? const ['', ''] : lines);
        subtitleController.add(state.subtitle);
      case 'error':
        final failure = AetherFailure.fromMap(e);
        lastFailure = failure;
        debugPrint('Aether[$tag]: ${failure.describe()}');
        errorController.add(failure.message);
        _failures.add(failure);
      case 'ended':
        debugPrint('Aether[$tag]: ended'
            '${e['why'] == null ? '' : ' (${e['why']})'}');
        state =
            state.copyWith(completed: true, playing: false, buffering: false);
        completedController.add(true);
        playingController.add(false);
        bufferingController.add(false);
        _feedRebuffers();
      case 'log':
        debugPrint(
            'Aether[$tag]: ${AetherChannel.withoutLinks('${e['text']}')}');
    }
  }

  void _onState(String engineState, String enginePhase) {
    phase = enginePhase;
    final playing = switch (engineState) {
      'playing' => true,
      'paused' || 'idle' || 'ended' => false,
      _ when engineState.startsWith('error') => false,
      _ => state.playing,
    };
    final buffering = enginePhase == 'loading' ||
        enginePhase == 'rebuffering' ||
        enginePhase == 'seeking' ||
        enginePhase.startsWith('stalled');
    final completed = engineState == 'ended';
    if (playing != state.playing) {
      state = state.copyWith(playing: playing);
      playingController.add(playing);
    }
    if (buffering != state.buffering) {
      state = state.copyWith(buffering: buffering);
      bufferingController.add(buffering);
    }
    if (completed != state.completed) {
      state = state.copyWith(completed: completed);
      completedController.add(completed);
    }
    _feedRebuffers();
  }

  static Duration? _seconds(Object? v) => v is num && v.isFinite && v >= 0
      ? Duration(microseconds: (v * 1e6).round())
      : null;

  void _onTime(Map<Object?, Object?> e) {
    final live = e['live'] == true;
    final pos = _seconds(e['pos']);
    if (pos != null && pos != state.position) {
      state = state.copyWith(position: pos);
      positionController.add(pos);
    }
    // Live has no length: the screen goes by the channel (its scrubber is
    // the live timeline, from [liveRange]).
    final dur = live ? Duration.zero : (_seconds(e['dur']) ?? Duration.zero);
    if (dur != state.duration) {
      state = state.copyWith(duration: dur);
      durationController.add(dur);
    }
    final buf = _seconds(e['buf']);
    if (buf != null && buf != state.buffer) {
      state = state.copyWith(buffer: buf);
      bufferController.add(buf);
    }
    if (live) {
      final lo = _seconds(e['lo']), hi = _seconds(e['hi']);
      liveRange.value = AetherLiveRange(
        start: lo,
        end: hi,
        edge: _seconds(e['edge']),
        behind: _seconds(e['behind']),
      );
    } else if (liveRange.value != null) {
      liveRange.value = null;
    }
  }

  void _onTracks(Map<Object?, Object?> e) {
    final audio = <AudioTrack>[];
    for (final t in (e['audio'] as List? ?? const [])) {
      if (t is! Map) continue;
      final channels = (t['channels'] as num?)?.toInt();
      audio.add(AudioTrack(
        '${t['id']}',
        _name(t),
        t['language'] as String?,
        codec: t['codec'] as String?,
        channelscount: channels != null && channels > 0 ? channels : null,
        isDefault: t['default'] == true,
      ));
    }
    final subtitles = <SubtitleTrack>[];
    for (final t in (e['sub'] as List? ?? const [])) {
      if (t is! Map) continue;
      final codec = t['codec'] as String?;
      subtitles.add(SubtitleTrack(
        '${t['id']}',
        _name(t),
        t['language'] as String?,
        codec: codec,
        isDefault: t['default'] == true,
        image: _pictureCodec(codec),
      ));
    }
    final audioActive = e['audioActive'];
    final subActive = e['subActive'];
    final tracks = Tracks(
      video: [VideoTrack.auto(), VideoTrack.no()],
      audio: [AudioTrack.auto(), AudioTrack.no(), ...audio],
      subtitle: [SubtitleTrack.auto(), SubtitleTrack.no(), ...subtitles],
    );
    final track = Track(
      video: state.track.video,
      audio: audio.firstWhere((t) => t.id == '$audioActive',
          orElse: AudioTrack.auto),
      subtitle: subActive == null
          ? SubtitleTrack.no()
          : subtitles.firstWhere((t) => t.id == '$subActive',
              orElse: SubtitleTrack.no),
    );
    atmosTracks = {
      for (final t in (e['audio'] as List? ?? const []))
        if (t is Map &&
            (t['atmos'] == true || '${t['profile']}'.contains('Atmos')))
          '${t['id']}',
    };
    state = state.copyWith(tracks: tracks, track: track);
    tracksController.add(tracks);
    trackController.add(track);
  }

  int? _lastFetched;
  DateTime? _lastFetchedAt;

  /// The download speed from the provider: the engine's fetched bytes over
  /// the time between two snapshots, when it sends them (its own routes);
  /// else what it measured (the remote-HLS bypass).
  AetherTelemetry _withDownloadRate(AetherTelemetry t) {
    final fetched = t.fetchedBytes;
    if (fetched == null) return t;
    final now = DateTime.now();
    final last = _lastFetched, at = _lastFetchedAt;
    _lastFetched = fetched;
    _lastFetchedAt = now;
    if (last == null || at == null || fetched < last) return t;
    final ms = now.difference(at).inMilliseconds;
    if (ms < 200) return t;
    return t.withNetworkMbps((fetched - last) * 8 / ms / 1000);
  }

  /// Audio track ids the engine says carry Dolby Atmos.
  Set<String> atmosTracks = const {};

  /// How the audio reaches the receiver, in the engine's words
  /// (`activeAudioDecoder`): "Stream-copy (EAC3+JOC Atmos)", "TRUEHD → EAC3
  /// bridge", "TRUEHD Atmos → 7.1.4 ..." (objects rendered). Null until known.
  String? get audioPath {
    final p = info.value?.audioDecoder?.trim();
    return p == null || p.isEmpty ? null : p;
  }

  /// Dolby Atmos (or DTS:X heights) reaches the receiver for [trackId]: an
  /// Atmos stream passed through or TrueHD Atmos / DTS:X rendered with its
  /// heights; never through a channel bridge (owner, 1160: TrueHD Atmos
  /// came out E-AC-3 5.1 while the file said Atmos).
  bool atmosReaches(String trackId) {
    final path = audioPath?.toLowerCase();
    if (path == null) return atmosTracks.contains(trackId);
    return atmosPath(path);
  }

  @visibleForTesting
  static bool atmosPath(String path) {
    final p = path.toLowerCase();
    if (p.contains('bridge')) return false;
    return p.contains('atmos') || p.contains('joc') || p.startsWith('dts:x');
  }

  /// Channels a channel bridge sends (E-AC-3 = 5.1), null when it passes
  /// the track's own.
  int? get bridgedChannels {
    final p = audioPath?.toLowerCase() ?? '';
    return p.contains('eac3 bridge') ? 6 : null;
  }

  /// A track's name, with what the engine knows about it (commentary,
  /// forced, for the hard of hearing).
  static String? _name(Map<Object?, Object?> t) {
    final name = (t['name'] as String?)?.trim();
    final notes = [
      if (t['forced'] == true) 'Forced',
      if (t['hearingImpaired'] == true) 'SDH',
      if (t['commentary'] == true) 'Commentary',
    ];
    final base = name == null || name.isEmpty ? null : name;
    if (notes.isEmpty) return base;
    return [if (base != null) base, ...notes].join(' · ');
  }

  static bool _pictureCodec(String? codec) {
    final c = codec?.toLowerCase() ?? '';
    return c.contains('pgs') ||
        c.contains('dvb_sub') ||
        c.contains('dvd_sub') ||
        c.contains('hdmv');
  }

  void _onVideo(Map<Object?, Object?> e) {
    final v = AetherVideoInfo.fromMap(e);
    info.value = v;
    if (v.width != null && v.width != state.width) {
      state = state.copyWith(width: v.width);
      widthController.add(v.width);
    }
    if (v.height != null && v.height != state.height) {
      state = state.copyWith(height: v.height);
      heightController.add(v.height);
    }
  }
}

/// The engine's 1 Hz `LiveTelemetry` snapshot (the bridge's `telemetry`
/// event): download speed, the media's bitrate, the buffer ahead, dropped
/// frames and the bytes fetched. Null fields: not measured on this route.
@immutable
class AetherTelemetry {
  const AetherTelemetry({
    this.networkMbps,
    this.averageMbps,
    this.instantMbps,
    this.bufferSeconds,
    this.droppedFrames,
    this.fps,
    this.bytes,
    this.fetchedBytes,
  });

  factory AetherTelemetry.fromMap(Map<Object?, Object?> m) {
    double? d(Object? v) =>
        v is num && v.isFinite && v >= 0 ? v.toDouble() : null;
    int? i(Object? v) => v is num && v >= 0 ? v.toInt() : null;
    return AetherTelemetry(
      networkMbps: d(m['net']),
      averageMbps: d(m['avg']),
      instantMbps: d(m['inst']),
      bufferSeconds: d(m['buf']),
      droppedFrames: i(m['drop']),
      fps: d(m['fps']),
      bytes: i(m['bytes']),
      fetchedBytes: i(m['fetched']),
    );
  }

  AetherTelemetry withNetworkMbps(double mbps) => AetherTelemetry(
        networkMbps: mbps,
        averageMbps: averageMbps,
        instantMbps: instantMbps,
        bufferSeconds: bufferSeconds,
        droppedFrames: droppedFrames,
        fps: fps,
        bytes: bytes,
        fetchedBytes: fetchedBytes,
      );

  final double? networkMbps;
  final double? averageMbps;
  final double? instantMbps;
  final double? bufferSeconds;
  final int? droppedFrames;
  final double? fps;
  final int? bytes;

  /// Bytes the engine fetched from the provider (its own routes).
  final int? fetchedBytes;
}

/// Why an open (or a session) failed: AetherEngine's `PlaybackErrorKind`
/// token, its message, and the HTTP status / NSError code when there is one.
@immutable
class AetherFailure {
  const AetherFailure(
      {required this.kind, required this.message, this.domain, this.code});

  factory AetherFailure.fromMap(Map<Object?, Object?> m) => AetherFailure(
        kind: '${m['kind'] ?? 'loadFailed'}',
        message: '${m['message'] ?? 'The stream did not open'}',
        domain: m['domain'] is String ? m['domain'] as String : null,
        code: (m['code'] as num?)?.toInt(),
      );

  final String kind;
  final String message;
  final String? domain;
  final int? code;

  /// The provider refused (an HTTP status, its connection limit, its
  /// certificate): mpv would get the same answer.
  bool get providerRefused =>
      kind == 'sourceRefused' ||
      kind == 'sourceRateLimited' ||
      kind == 'sourceCertificateRejected';

  String describe() => '$kind${code == null ? '' : ' ($code)'}: '
      '${AetherChannel.withoutLinks(message)}';
}

/// What the engine keeps of a live channel (pause & rewind), on the
/// player's position axis.
@immutable
class AetherLiveRange {
  const AetherLiveRange({this.start, this.end, this.edge, this.behind});

  final Duration? start;
  final Duration? end;
  final Duration? edge;
  final Duration? behind;
}

/// The picture's facts, as the engine reports them.
@immutable
class AetherVideoInfo {
  const AetherVideoInfo({
    this.width,
    this.height,
    this.pixelAspect,
    this.format = 'sdr',
    this.sourceFormat = 'sdr',
    this.dvProfile,
    this.codec,
    this.fps,
    this.bitrate,
    this.videoDecoder,
    this.audioDecoder,
    this.route = '',
    this.audioDelivery = '',
    this.container,
  });

  factory AetherVideoInfo.fromMap(Map<Object?, Object?> m) {
    int? i(Object? v) => v is num && v > 0 ? v.toInt() : null;
    double? d(Object? v) =>
        v is num && v.isFinite && v > 0 ? v.toDouble() : null;
    String? s(Object? v) => v is String && v.isNotEmpty ? v : null;
    return AetherVideoInfo(
      width: i(m['w']),
      height: i(m['h']),
      pixelAspect: d(m['par']),
      format: s(m['format']) ?? 'sdr',
      sourceFormat: s(m['sourceFormat']) ?? 'sdr',
      dvProfile: i(m['dvProfile']),
      codec: s(m['codec']),
      fps: d(m['fps']),
      bitrate: i(m['bitrate']),
      videoDecoder: s(m['videoDecoder']),
      audioDecoder: s(m['audioDecoder']),
      route: s(m['route']) ?? '',
      audioDelivery: s(m['audioDelivery']) ?? '',
      container: s(m['container']),
    );
  }

  final int? width;
  final int? height;
  final double? pixelAspect;

  /// What reaches the TV: sdr, hdr10, hdr10Plus, dolbyVision, hlg.
  final String format;

  /// What the stream carries (differs on a TV that can't show it).
  final String sourceFormat;
  final int? dvProfile;
  final String? codec;
  final double? fps;
  final int? bitrate;
  final String? videoDecoder;
  final String? audioDecoder;

  /// remoteBypass / loopback (Apple's player) or software (the engine's).
  final String route;

  /// streamCopy (passed through: Atmos reaches the receiver), decoded...
  final String audioDelivery;
  final String? container;

  /// The picture's shape (width over height, pixel aspect included).
  double? get ratio {
    final w = width, h = height;
    if (w == null || h == null || h == 0) return null;
    return w * (pixelAspect ?? 1) / h;
  }

  /// [codec] as the quality tags name it (Android's Multiview, mpv's
  /// DesktopLiveRecovery: H.264, HEVC...).
  static String? codecLabel(String? codec) {
    final c = codec?.trim().toLowerCase() ?? '';
    if (c.isEmpty) return null;
    if (c.contains('hevc') || c.contains('h265') || c.contains('h.265')) {
      return 'HEVC';
    }
    if (c.contains('h264') || c.contains('avc') || c.contains('h.264')) {
      return 'H.264';
    }
    if (c.contains('av1')) return 'AV1';
    if (c.contains('vp9')) return 'VP9';
    if (c.contains('mpeg2')) return 'MPEG-2';
    return codec!.trim().toUpperCase();
  }

  /// The badge for what reaches the TV, null for SDR.
  String? get dynamicRangeLabel => switch (format) {
        'dolbyVision' => 'Dolby Vision',
        'hdr10Plus' => 'HDR10+',
        'hdr10' => 'HDR10',
        'hlg' => 'HLG',
        _ => null,
      };
}

/// The `vesper/aether` channel (VesperAetherPlugin.swift).
class AetherChannel {
  AetherChannel._();

  static const _channel = MethodChannel('vesper/aether');
  static final Map<int, AetherPlayer> _players = {};
  static bool _hooked = false;

  static void _hook() {
    if (_hooked) return;
    _hooked = true;
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'event':
          final args = call.arguments;
          if (args is Map) {
            final id = (args['id'] as num?)?.toInt();
            _players[id]?._onEvent(args);
          }
        case 'log':
          final lines = call.arguments;
          if (lines is List) {
            for (final line in lines) {
              debugPrint('AetherEngine: ${withoutLinks('$line')}');
            }
          }
      }
      return null;
    });
  }

  static Future<Object?> invoke(String method, Map<String, Object?> args) {
    _hook();
    return _channel.invokeMethod<Object?>(method, args);
  }

  static Future<bool> create(int id) async {
    try {
      final answer = await invoke('create', {'id': id});
      final ok = answer is Map && answer['ok'] == true;
      if (!ok) {
        debugPrint('Aether: player $id did not start '
            '(${answer is Map ? answer['why'] : answer})');
      }
      return ok;
    } catch (e) {
      debugPrint('Aether: player $id did not start ($e)');
      return false;
    }
  }

  /// Where the player's picture shows (window points), or hidden.
  static Future<void> frame(int id, Rect rect) => invoke('frame', {
        'id': id,
        'x': rect.left,
        'y': rect.top,
        'w': rect.width,
        'h': rect.height,
      }).catchError((Object e) {
        debugPrint('Aether: frame failed ($e)');
        return null;
      });

  static Future<void> hide(int id) =>
      invoke('hide', {'id': id}).catchError((Object e) => null);

  /// Lines for Send log without links (they can hold a provider's user
  /// name and password); the host stays.
  static String withoutLinks(String raw) => raw.replaceAllMapped(
          RegExp(r'[a-z][a-z0-9+.-]*://\S+', caseSensitive: false), (m) {
        final host = Uri.tryParse(m[0]!)?.host ?? '';
        return host.isEmpty ? '<link>' : '<$host>';
      });
}
