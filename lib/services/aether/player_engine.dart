// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import '../../models/channel.dart';
import '../../utils/desktop_platform.dart' show isAppleTv, isIosTarget;
import 'aether_player.dart';
import 'hdr_streams.dart';

/// Settings > Playback > Video player (iPhone / iPad / Apple TV on iOS /
/// tvOS 18+): which engine plays full screen.
enum PlayerEngineChoice {
  /// mpv, and AetherEngine for the streams that need it: Dolby Vision or
  /// HDR (owner, 2026-12-12: "had Aether kicks in when DV or HDR is
  /// needed"). Full screen keeps the preview's mpv (same stream, no second
  /// connection) unless the stream is DV / HDR; mpv when a stream won't
  /// open on AetherEngine (and on older systems).
  automatic('auto'),

  /// AetherEngine for every full screen: no switch to mpv when a stream
  /// won't open (for testing; older systems still play with mpv).
  aether('aether'),

  /// mpv only, as before AetherEngine.
  mpv('mpv');

  const PlayerEngineChoice(this.id);
  final String id;

  static PlayerEngineChoice parse(String? id) =>
      values.firstWhere((c) => c.id == id,
          orElse: () => PlayerEngineChoice.automatic);
}

/// The player engine on Apple (dev-notes/aether-engine.md). AetherEngine
/// (third_party/vesper_aether) plays the full-screen player on iOS / tvOS
/// 18+ when the build carries it; previews, the mini player, Multiview and
/// trailers stay on mpv (several pictures at once, Flutter textures).
class PlayerEngine {
  PlayerEngine._();

  static bool _available = false;
  static String _why = 'not checked';
  static String _version = '';
  static Future<void>? _checking;

  /// AetherEngine can play here (an Apple device on 18+, the engine in
  /// this build). False until [check] answered.
  static bool get aetherAvailable => _available;

  /// Why it can't (Send log, Settings' help line).
  static String get aetherWhy => _why;

  /// The engine's version line ("AetherEngine 7.78.0").
  static String get aetherVersion => _version;

  /// The viewer's choice (set at startup and by Settings).
  static PlayerEngineChoice choice = PlayerEngineChoice.automatic;

  /// Asks the plugin once (at startup on iPhone / iPad / Apple TV).
  static Future<void> check() => _checking ??= _check();

  static Future<void> _check() async {
    if (!(isAppleTv || isIosTarget)) {
      _why = 'not an iPhone, iPad or Apple TV';
      return;
    }
    try {
      final answer = await AetherChannel.invoke('available', const {});
      final map = answer is Map ? answer : const {};
      _available = map['ok'] == true;
      _why = '${map['why'] ?? 'no answer'}';
      _version = '${map['version'] ?? ''}';
      debugPrint('PlayerEngine: AetherEngine '
          '${_available ? 'ready ($_version)' : 'not used ($_why)'} on '
          '${isAppleTv ? 'tvOS' : 'iOS'} ${map['os'] ?? '?'} · choice '
          '${choice.id}');
    } catch (e) {
      _available = false;
      _why = 'plugin missing ($e)';
      debugPrint('PlayerEngine: AetherEngine not used ($_why)');
    }
  }

  @visibleForTesting
  static void debugSet({required bool available, String why = 'test'}) {
    _available = available;
    _why = why;
    _checking = Future.value();
  }

  @visibleForTesting
  static void debugReset() {
    _available = false;
    _why = 'not checked';
    _version = '';
    _checking = null;
    choice = PlayerEngineChoice.automatic;
    _failedHere.clear();
    _mpvFailedHere.clear();
  }

  /// Links mpv couldn't open this run while the provider answered them
  /// (Automatic: AetherEngine plays them full screen). LOG-WZJQCV (iPhone,
  /// iOS 27.2.1): every https channel of one playlist failed in mpv's own
  /// TLS (mbedTLS) while AetherEngine played them.
  static final Set<String> _mpvFailedHere = {};
  static final StreamController<String> _mpvFailures =
      StreamController<String>.broadcast();

  /// A link mpv just failed on ([noteMpvFailed]).
  static Stream<String> get mpvFailures => _mpvFailures.stream;

  /// mpv said "Failed to open" [channel] and its provider answered that
  /// same link (not a refusal: AetherEngine would get it too).
  static void noteMpvFailed(Channel channel) {
    if (!_mpvFailedHere.add(_key(channel))) return;
    debugPrint('PlayerEngine: ${channel.name}: mpv could not open it, its '
        'full screen goes to AetherEngine this run');
    _mpvFailures.add(_key(channel));
  }

  /// [channel]'s link is the one [noteMpvFailed] named ([mpvFailures]).
  static bool isKeyOf(Channel channel, String key) => _key(channel) == key;

  /// Links that didn't open on AetherEngine this run (Automatic only): they
  /// open with mpv straight away next time.
  static final Set<String> _failedHere = {};

  /// Full screen for [channel], opened now: AetherEngine? Automatic: only
  /// when the stream is already known to be DV / HDR or Atmos / TrueHD
  /// ([knownForAether]);
  /// else mpv opens it and [switchOnFacts] decides once it decoded.
  static bool useAetherFor(Channel channel) => decide(channel).aether;

  /// [decide] for [channel] with this device's state.
  static EngineDecision decide(Channel channel, {bool fromPreview = false}) {
    final known = knownForAether(channel);
    return decideWith(
      choice: choice,
      available: _available,
      failedHere: _failedHere.contains(_key(channel)),
      mpvFailedHere: _mpvFailedHere.contains(_key(channel)),
      fromPreview: fromPreview,
      known: known.range,
      knownAtmos: known.atmos,
      knownWhy: known.why,
    );
  }

  /// The decision table (no device state: tests). [fromPreview] = the
  /// guide's / Home's mpv preview already plays the stream.
  static EngineDecision decideWith({
    required PlayerEngineChoice choice,
    required bool available,
    required bool failedHere,
    required bool fromPreview,
    bool mpvFailedHere = false,
    StreamRange known = StreamRange.unknown,
    bool knownAtmos = false,
    String knownWhy = 'not known HDR / Atmos',
  }) {
    EngineDecision mpv(String why, {bool watch = false}) => EngineDecision(
        fromPreview ? EngineStart.keepPreview : EngineStart.mpv, why,
        watch: watch);
    if (!available) return mpv('AetherEngine not on this device');
    switch (choice) {
      case PlayerEngineChoice.mpv:
        return mpv('mpv chosen in Settings');
      case PlayerEngineChoice.aether:
        return const EngineDecision(
            EngineStart.aether, 'AetherEngine chosen in Settings');
      case PlayerEngineChoice.automatic:
        if (failedHere) return mpv('AetherEngine failed on it this run');
        // The reverse: mpv couldn't open it (a dead preview isn't kept).
        if (mpvFailedHere) {
          return const EngineDecision(
              EngineStart.aether, 'mpv could not open it this run');
        }
        // Atmos / TrueHD only when known before opening: a switch after
        // mpv decoded the sound would be a second open just for audio.
        if (known.isHdr || knownAtmos) {
          return EngineDecision(EngineStart.aether, knownWhy);
        }
        return mpv(knownWhy, watch: true);
    }
  }

  /// How far behind live AetherEngine plays a live channel (its
  /// `LoadOptions.liveEdgeCushionSeconds`), from Settings > Playback >
  /// Live buffer ([liveBufferMs]: 0 = off, < 0 = Gradual, else ms). The
  /// engine's own join kept ~1.5-2 s of runway: Binary01 (LOG-CSS4JW,
  /// iPhone, a slow bursty provider) stalled ~8 s into every channel
  /// ("#524 the client is running thin"). Never under 4 s; Gradual (which
  /// grows Android's cushion as it plays) = 8 s; at most the engine's 45.
  static double liveCushionSeconds(int liveBufferMs) {
    if (liveBufferMs < 0) return 8;
    return (liveBufferMs / 1000).clamp(4, 45).toDouble();
  }

  /// Automatic, mpv playing full screen: what it decoded ([range]) asks
  /// for AetherEngine (once: a failure there is remembered).
  static bool switchOnFacts(Channel channel, StreamRange range) =>
      switchOnFactsWith(
          choice: choice,
          available: _available,
          failedHere: _failedHere.contains(_key(channel)),
          range: range);

  static bool switchOnFactsWith({
    required PlayerEngineChoice choice,
    required bool available,
    required bool failedHere,
    required StreamRange range,
  }) =>
      available &&
      choice == PlayerEngineChoice.automatic &&
      !failedHere &&
      range.isHdr;

  /// Automatic: an open that failed on AetherEngine goes to mpv, unless
  /// the provider itself refused (mpv would get the same answer).
  static bool shouldFallBack(AetherFailure failure) =>
      choice == PlayerEngineChoice.automatic && !failure.providerRefused;

  /// Remembers [channel] for mpv this run (after [shouldFallBack]).
  static void noteFailed(Channel channel) => _failedHere.add(_key(channel));

  static String _key(Channel channel) => channel.url;

  /// A new full-screen player: AetherEngine's or null (the caller makes an
  /// mpv one).
  static Player? newAetherPlayer(Channel channel,
      {String tag = 'full screen'}) {
    final decision = decide(channel);
    if (!decision.aether) return null;
    final platform = AetherPlayer(tag: tag);
    debugPrint('PlayerEngine: ${channel.name}: full screen -> AetherEngine '
        '(${decision.why}; ${channel.isLive ? 'live' : 'movie / episode'}, '
        'choice ${choice.id})');
    return Player(platformPlayer: platform);
  }
}

/// Where a full screen starts.
enum EngineStart {
  /// The preview's mpv player and stream, as they are.
  keepPreview,

  /// A new mpv player.
  mpv,

  /// AetherEngine (a preview lets its stream go first: one connection).
  aether,
}

/// [PlayerEngine.decide]'s answer, with its reason for the Send log.
class EngineDecision {
  const EngineDecision(this.start, this.why, {this.watch = false});

  final EngineStart start;
  final String why;

  /// mpv plays and AetherEngine takes over if it decodes DV / HDR.
  final bool watch;

  bool get aether => start == EngineStart.aether;

  @override
  String toString() =>
      '${start.name}${watch ? ' (watching for HDR)' : ''}: $why';
}

/// [player] plays through AetherEngine (not mpv).
bool isAetherPlayer(Player player) => player.platform is AetherPlayer;

/// [player]'s AetherEngine side, null for mpv.
AetherPlayer? aetherOf(Player player) {
  final p = player.platform;
  return p is AetherPlayer ? p : null;
}

/// mpv's side of [player], null for AetherEngine.
NativePlayer? mpvOf(Player player) {
  final p = player.platform;
  return p is NativePlayer ? p : null;
}
