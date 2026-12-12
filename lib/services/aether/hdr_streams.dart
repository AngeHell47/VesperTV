// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import '../../models/channel.dart';
import '../archive_playback_sources.dart'
    show archiveStreamFormats, archiveStreamLabel;
import '../storage_service.dart';

/// A stream's dynamic range, as far as the Automatic engine cares
/// ([PlayerEngine]): AetherEngine plays the HDR ones full screen.
enum StreamRange {
  unknown('unknown'),
  sdr('SDR'),
  hdr10('HDR10'),
  hlg('HLG'),
  dolbyVision('Dolby Vision');

  const StreamRange(this.label);
  final String label;

  /// Dolby Vision or HDR (HDR10 / HDR10+ / HLG).
  bool get isHdr => this == hdr10 || this == hlg || this == dolbyVision;
}

/// What mpv decoded: `video-params/gamma`, `/primaries`, `/colormatrix`,
/// the track's Dolby Vision profile, codec and height.
class MpvVideoFacts {
  const MpvVideoFacts({
    this.gamma = '',
    this.primaries = '',
    this.colormatrix = '',
    this.dvProfile,
    this.codec = '',
    this.height,
    this.audioCodec = '',
  });

  final String gamma;
  final String primaries;
  final String colormatrix;
  final int? dvProfile;
  final String codec;
  final int? height;

  /// mpv's `audio-codec-name` (truehd, eac3, aac...).
  final String audioCodec;

  /// Nothing decoded yet (no picture parameters).
  bool get empty => gamma.isEmpty && primaries.isEmpty && height == null;

  StreamRange get range {
    final g = gamma.toLowerCase(), p = primaries.toLowerCase();
    final m = colormatrix.toLowerCase();
    if ((dvProfile ?? 0) > 0 || m.contains('dolbyvision')) {
      return StreamRange.dolbyVision;
    }
    if (g == 'pq') return StreamRange.hdr10;
    if (g == 'hlg') return StreamRange.hlg;
    // BT.2020 colours without a PQ / HLG curve: mpv hasn't named the curve
    // (or it's a wide-gamut master): AetherEngine shows it as it is.
    if (p == 'bt.2020' || p == 'bt2020') return StreamRange.hdr10;
    if (empty) return StreamRange.unknown;
    return StreamRange.sdr;
  }

  /// The Send log's words: "HDR10 pq bt2020", "SDR h264 1080p".
  String describe() {
    final codecWord = codec.trim().split(RegExp(r'[\s(]')).first;
    final parts = <String>[
      range.label,
      if ((dvProfile ?? 0) > 0) 'profile $dvProfile',
      if (range.isHdr && gamma.isNotEmpty) gamma.toLowerCase(),
      if (range.isHdr && primaries.isNotEmpty)
        primaries.toLowerCase().replaceAll('.', ''),
      if (!range.isHdr && codecWord.isNotEmpty) codecWord.toLowerCase(),
      if (!range.isHdr && height != null) '${height}p',
    ];
    return parts.join(' ');
  }

  /// mpv's facts for [player] (null for AetherEngine or before a picture).
  static Future<MpvVideoFacts?> read(Player player) async {
    final native = player.platform;
    if (native is! NativePlayer) return null;
    Future<String> get(String name) async {
      try {
        return (await native.getProperty(name)).trim();
      } catch (_) {
        return '';
      }
    }

    final facts = MpvVideoFacts(
      gamma: await get('video-params/gamma'),
      primaries: await get('video-params/primaries'),
      colormatrix: await get('video-params/colormatrix'),
      dvProfile:
          int.tryParse(await get('current-tracks/video/dolby-vision-profile')),
      codec: await get('video-codec'),
      height: int.tryParse(await get('video-params/h')),
      audioCodec: await get('audio-codec-name'),
    );
    return facts.empty ? null : facts;
  }
}

/// Words in a name or a Media Hub stream's tags that say DV / HDR.
StreamRange rangeFromFormats(Iterable<String> formats) {
  var out = StreamRange.unknown;
  for (final f in formats) {
    switch (f) {
      case 'Dolby Vision':
        return StreamRange.dolbyVision;
      case 'HDR10+' || 'HDR10' || 'HDR':
        out = StreamRange.hdr10;
      case 'HLG':
        if (out == StreamRange.unknown) out = StreamRange.hlg;
    }
  }
  return out;
}

/// A channel or file named HDR / HDR10 / HLG / Dolby Vision ("ESPN 4K
/// HDR"). A bare "DV" isn't trusted in a channel name (it means other
/// things there); Media Hub's tags read it ([rangeFromFormats]).
StreamRange rangeFromName(String name) {
  final n = name.toLowerCase();
  if (RegExp(r'\b(dolby[ ._-]*vision|dovi)\b').hasMatch(n)) {
    return StreamRange.dolbyVision;
  }
  if (RegExp(r'\bhdr(10)?\b|\bhdr10\s*\+').hasMatch(n)) {
    return StreamRange.hdr10;
  }
  if (RegExp(r'\bhlg\b').hasMatch(n)) return StreamRange.hlg;
  return StreamRange.unknown;
}

/// AetherEngine's `sourceFormat` (what the stream carries).
StreamRange rangeFromAether(String sourceFormat) => switch (sourceFormat) {
      'dolbyVision' => StreamRange.dolbyVision,
      'hdr10' || 'hdr10Plus' => StreamRange.hdr10,
      'hlg' => StreamRange.hlg,
      'sdr' => StreamRange.sdr,
      _ => StreamRange.unknown,
    };

/// Channels / titles this device has seen decode DV or HDR, so a full
/// screen opened straight away (OK twice in the guide, a movie, Continue
/// Watching) goes to AetherEngine at once instead of opening twice. Like
/// [Real4kChannels]: earned by a real decode (mpv's or AetherEngine's),
/// lost when the same channel decodes SDR. Device-only.
class HdrChannels {
  HdrChannels._();

  static final ValueNotifier<Set<String>> ids = ValueNotifier(const {});
  static StorageService? _storage;

  static const int _max = 500;

  static void init(StorageService storage) {
    _storage = storage;
    ids.value = storage.getHdrChannels();
  }

  static bool contains(String id) => ids.value.contains(id);

  /// What [id] decoded at; unknown changes nothing.
  static void record(String id, StreamRange range) {
    if (id.isEmpty || range == StreamRange.unknown) return;
    final current = ids.value;
    if (range.isHdr == current.contains(id)) return;
    final next = {...current};
    if (range.isHdr) {
      next.add(id);
      // Oldest first in a LinkedHashSet: drop the oldest past the cap.
      while (next.length > _max) {
        next.remove(next.first);
      }
    } else {
      next.remove(id);
    }
    ids.value = next;
    _storage?.setHdrChannels(next);
  }

  @visibleForTesting
  static void debugReset() {
    _storage = null;
    ids.value = const {};
  }
}

/// Titles this device has seen carry Dolby Atmos (AetherEngine's tracks)
/// or TrueHD (mpv's audio codec): AetherEngine keeps Atmos with height
/// (mpv makes plain channels of it; tvOS has no passthrough). Only
/// learned, never unlearned from mpv (it can't see E-AC-3 Atmos).
/// Device-only.
class AtmosTitles {
  AtmosTitles._();

  static final ValueNotifier<Set<String>> ids = ValueNotifier(const {});
  static StorageService? _storage;
  static const int _max = 500;

  static void init(StorageService storage) {
    _storage = storage;
    ids.value = storage.getAtmosTitles();
  }

  static bool contains(String id) => ids.value.contains(id);

  static void record(String id) {
    if (id.isEmpty || contains(id)) return;
    final next = {...ids.value, id};
    while (next.length > _max) {
      next.remove(next.first);
    }
    ids.value = next;
    _storage?.setAtmosTitles(next);
  }

  @visibleForTesting
  static void debugReset() {
    _storage = null;
    ids.value = const {};
  }
}

/// "Atmos" or "TrueHD" in a name or stream tags ("DDP5.1 Atmos", "DD+
/// Atmos", "TrueHD.7.1.Atmos", "DDPA5.1"); null when neither.
String? atmosWordIn(String text) {
  final t = text.toLowerCase();
  if (RegExp(r'\batmos\b|\bddpa\s?\d').hasMatch(t)) return 'Atmos';
  if (RegExp(r'\btrue[ ._-]?hd\b').hasMatch(t)) return 'TrueHD';
  return null;
}

/// What the app knows before [channel] opens that asks for AetherEngine,
/// and from where (for the Send log): DV / HDR first (the memory, Media
/// Hub's tags, the name), then Atmos / TrueHD (the memory, the tags, the
/// name). Owner, 2026-12-12: "Yes they should start with Aether" (Atmos).
({StreamRange range, bool atmos, String why}) knownForAether(Channel channel) {
  if (HdrChannels.contains(channel.id)) {
    return (range: StreamRange.hdr10, atmos: false, why: 'remembered HDR');
  }
  final option = channel.mediaFileInfo?.option;
  if (option != null) {
    final r = rangeFromFormats(archiveStreamFormats(option));
    if (r.isHdr) return (range: r, atmos: false, why: 'tags say ${r.label}');
  }
  final r = rangeFromName(channel.name);
  if (r.isHdr) return (range: r, atmos: false, why: 'name says ${r.label}');
  if (AtmosTitles.contains(channel.id)) {
    return (
      range: StreamRange.unknown,
      atmos: true,
      why: 'remembered Atmos / TrueHD'
    );
  }
  if (option != null) {
    final s = option.stream;
    final word = atmosWordIn(archiveStreamLabel(
        '${s.name ?? ''} ${s.title ?? ''} ${s.fileName ?? ''}'));
    if (word != null) {
      return (range: StreamRange.unknown, atmos: true, why: 'tags say $word');
    }
  }
  final word = atmosWordIn(channel.name);
  if (word != null) {
    return (range: StreamRange.unknown, atmos: true, why: 'name says $word');
  }
  return (
    range: StreamRange.unknown,
    atmos: false,
    why: 'not known HDR / Atmos'
  );
}
