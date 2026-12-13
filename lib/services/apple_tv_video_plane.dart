// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/desktop_platform.dart' show isAppleTv;
import '../widgets/plane_video.dart';
import '../utils/video_fit.dart';
import 'app_log.dart';
import 'apple_tv_display.dart';
import 'apple_tv_render_size.dart';
import 'radio_detect.dart';

/// mpv's drawing on the plane ([AppleTvVideoPlane]). One sharp scale
/// (catmull_rom) from the stream to the screen's real pixels: the texture
/// path drew the picture at the stream's size (or 1920x1080 for a 4K one
/// that fell behind) and Flutter stretched it with bilinear filtering. 10-bit
/// frames stay 10-bit (no `nv12`), and with `target-colorspace-hint` an
/// HDR10 / HLG stream reaches the TV as HDR. The costly parts of mpv's
/// default drawing stay off (sigmoid, deband, the per-frame HDR peak).
const appleTvPlaneDrawing = <String, String>{
  'hwdec-image-format': 'no',
  'scale': 'catmull_rom',
  'dscale': 'catmull_rom',
  'cscale': 'bilinear',
  'sigmoid-upscaling': 'no',
  'linear-downscaling': 'no',
  'correct-downscaling': 'yes',
  'deband': 'no',
  'dither': 'fruit',
  'hdr-compute-peak': 'no',
  'tone-mapping': 'auto',
  'target-colorspace-hint': 'yes',
  'target-prim': 'auto',
  'target-trc': 'auto',
  'keepaspect': 'yes',
  'video-zoom': '0',
  'panscan': '0',
  'video-scale-x': '1',
  'video-scale-y': '1',
  'gpu-api': 'vulkan',
  'gpu-context': 'moltenvk',
};

/// What the plane's switch back never gives back: the texture's output
/// doesn't use them, and changing them while the plane's output still runs
/// rebuilds it with no window. 1066 restored `wid` first: "WinID missing",
/// the output failed and mpv turned the video off on every Back to the
/// guide (LOG-7DNXMK: black preview, sound on, black full screen again).
const _keptOnDetach = {'vo', 'wid', 'gpu-api', 'gpu-context', 'hwdec'};

/// The plane's switch back to the texture, in order, from mpv's values
/// before the plane ([before]): (1) the decoder format the texture needs
/// (nv12; the output switch makes a new decoder with it), (2) the texture's
/// output while `wid` still names the plane, (3) the rest of its drawing
/// (fast drawing, sizes), never [_keptOnDetach].
List<(String, String)> planeDetachSteps(Map<String, String> before) {
  final format = before['hwdec-image-format'] ?? '';
  final vo = before['vo'] ?? '';
  return [
    if (format.isNotEmpty) ('hwdec-image-format', format),
    ('vo', vo.isEmpty ? 'libmpv' : vo),
    for (final e in before.entries)
      if (!_keptOnDetach.contains(e.key) &&
          e.key != 'hwdec-image-format' &&
          e.value.isNotEmpty)
        (e.key, e.value),
  ];
}

/// A picture mode ([VideoFit]) as mpv's own sizing on the plane: mpv fits the
/// picture to the screen (keepaspect), `video-scale-x` / `-y` then make it
/// the box the Flutter path draws ([VideoFit.sizeIn]), the screen's edge
/// crops what overflows. [ratio] = the picture's shape (media_kit's video
/// rect), null = not known yet (as fitted).
Map<String, String> planeFitProps(VideoFit fit, Size pane, double? ratio) {
  String f(double v) => v.toStringAsFixed(4);
  if (ratio == null ||
      !ratio.isFinite ||
      ratio <= 0 ||
      !pane.isFinite ||
      pane.isEmpty) {
    return {'video-scale-x': f(1), 'video-scale-y': f(1)};
  }
  final box = fit.sizeIn(pane, ratio);
  final fitted = VideoFit.fit.sizeIn(pane, ratio);
  return {
    'video-scale-x': f(box.width / fitted.width),
    'video-scale-y': f(box.height / fitted.height),
  };
}

/// The stream's dynamic range for the TV's mode ([AppleTvDisplayMatch]):
/// `pq` (HDR10), `hlg`, else `sdr`. [gamma] = mpv's `video-params/gamma`.
String dynamicRangeOf(String gamma) => switch (gamma.trim().toLowerCase()) {
      'pq' => 'pq',
      'hlg' => 'hlg',
      _ => 'sdr',
    };

/// Apple TV: the guide's player drawn by mpv itself on a native Metal layer
/// behind the transparent Flutter view (`vo=gpu-next`, Vulkan through
/// MoltenVK, the vendored plugin's `VesperVideoPlane.swift`), the way
/// NuvioTVOS and MPVKit's own tvOS demo draw. The texture path (mpv into an
/// OpenGL ES texture that Flutter draws) judders at 0 dropped frames (no
/// presentation timing), softens the picture and drops 3-9 % of 4K60 HDR
/// frames on the owner's A1842 (10-bit frames converted to 8-bit `nv12` for
/// OpenGL ES, then tone-mapped to SDR): box test 2026-11-28, LOG-JCT7GV,
/// LOG-UJGFRE, LOG-BFKPGV ("the screen is so much clearer on my Homatics").
///
/// Every place that shows the guide's player (full screen, the guide's
/// preview, Home's and Sports Trak's mini players) is a [PlaneVideo]: it
/// asks for the plane for its player ([want]) and, once mpv draws there
/// ([showing]), clears its rect so the plane shows through; after each frame
/// the topmost visible hole's rect goes to the native side, which moves the
/// plane there (like Android's native surface, NativeVideoHole). mpv keeps
/// drawing the screen's full size whatever the place: moving between
/// places is only the layer's frame. 1066 / 1067 switched mpv's output
/// between the plane and the texture on every full screen / Back: each
/// switch rebuilt the decoder mid-stream (a spinner at each step, once a
/// fall back to software decoding, LOG-7DNXMK and the live log 2026-11-28).
/// The switch to the plane now happens once per player, before its stream
/// starts when it can.
///
/// The TV's mode switches tear down the display pipeline and presenting
/// Vulkan frames meanwhile crashes MoltenVK (NuvioTVOS's note), so mpv's
/// video is off during each one ([holdForModeSwitch], also for the switch
/// back to the TV's own mode) and after a trip to the background until it
/// settled ([whenDisplaySafe]). A player whose picture never reaches the
/// plane goes back to the texture for good; a start the app didn't survive
/// turns the plane off for the next run. Send log: `VideoPlane:`.
class AppleTvVideoPlane {
  AppleTvVideoPlane._();

  static const _channel = MethodChannel('com.alexmercerind/media_kit_video');

  /// SharedPreferences flag: the plane was starting (set before mpv switches
  /// to it, cleared a few seconds after its first frames).
  static const startingKey = 'vesper_atv_plane_starting';

  /// A decoded picture this long without the plane showing it = the plane
  /// doesn't work for this player ([planeVerdict]).
  static const startTimeout = Duration(seconds: 4);

  /// Playback moving (not idle, not waiting for its cache) this long with
  /// no picture decoded at all = the plane doesn't work for this player.
  static const movingTimeout = Duration(seconds: 12);

  /// Nothing decoded or moving after this: back to the texture for now (a
  /// stream that never opened), the player may try the plane again.
  static const openTimeout = Duration(seconds: 60);

  /// The player whose picture is on the plane: its page leaves the video
  /// area clear. Null = Flutter draws every picture (the texture).
  static final ValueNotifier<Player?> showing = ValueNotifier(null);

  static Player? _attached;
  static final _failed = Expando<bool>('planeFailed');

  /// mpv's display aspect for [_aspectOf], read at [_aspectAt].
  static Player? _aspectOf;
  static double? _aspect;
  static DateTime _aspectAt = DateTime(0);

  /// The last picture mode asked for (the 10 s watch applies it again once
  /// a new stream's shape is known).
  static (VideoFit, Size)? _lastFit;
  static final Map<String, String> _before = {};
  static String _vidBefore = '';
  static Timer? _watch;
  static Map<String, String> _fitApplied = const {};
  static bool _off = false;
  static bool _checked = false;
  static Future<void> _queue = Future.value();

  /// This run can use the plane (Apple TV, the plugin has it, the last start
  /// didn't end the app).
  static bool get available => isAppleTv && !_off;

  /// [player] draws on the plane now.
  static bool isOn(Player? player) =>
      player != null && identical(_attached, player);

  /// One change at a time (a quick Back while the plane starts).
  static Future<T> _serial<T>(Future<T> Function() job) {
    final done = Completer<T>();
    _queue = _queue.then((_) async {
      try {
        done.complete(await job());
      } catch (e, s) {
        done.completeError(e, s);
      }
    });
    return done.future;
  }

  static Future<String> _get(NativePlayer native, String name) async {
    try {
      return (await native.getProperty(name)).trim();
    } catch (_) {
      return '';
    }
  }

  static Future<void> _set(NativePlayer native, String name, String value) =>
      native.setProperty(name, value).catchError((Object e) {
        debugPrint('VideoPlane: $name=$value failed: $e');
      });

  /// Once per run: a start the app didn't survive last time keeps the plane
  /// off for this run (the flag is cleared, so the next run tries again).
  static Future<bool> _firstStartAllowed() async {
    if (_checked) return !_off;
    _checked = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(startingKey) ?? false) {
        _off = true;
        await prefs.remove(startingKey);
        debugPrint('VideoPlane: off for this run: the app ended while mpv '
            'was starting on the plane last time');
      }
    } catch (_) {}
    return !_off;
  }

  static Future<void> _flagStarting(bool on) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (on) {
        await prefs.setBool(startingKey, true);
      } else {
        await prefs.remove(startingKey);
      }
    } catch (_) {}
  }

  /// A [PlaneVideo] shows [player]: mpv draws it on the plane from now on
  /// (unless it can't: [player] stays on the texture).
  static void want(Player player, {required String why}) {
    if (!available || identical(_attached, player) || _failed[player] == true) {
      return;
    }
    unawaited(attach(player, why: why));
  }

  /// mpv switches [player] to the plane; false = it stays on the texture
  /// (not Apple TV, no window, failed before). Whether frames come is
  /// checked beside it ([_confirm]): [showing] says when.
  static Future<bool> attach(Player player, {required String why}) =>
      _serial(() => _attach(player, why));

  static Future<bool> _attach(Player player, String why) async {
    if (!isAppleTv || _off) return false;
    if (identical(_attached, player)) return true;
    if (_failed[player] == true) return false;
    final native = player.platform;
    if (native is! NativePlayer || native.disposed) return false;
    if (!await _firstStartAllowed()) return false;
    // Never while the TV switches its mode (MoltenVK).
    await AppleTvDisplayMatch.settled();
    if (native.disposed) return false;
    endHold('another picture takes the plane');
    final other = _attached;
    if (other != null) await _detach(other, 'another picture takes the plane');
    Map<String, Object?>? shown;
    try {
      shown =
          await _channel.invokeMapMethod<String, Object?>('VesperPlane.Show');
    } on MissingPluginException {
      _off = true;
      return false;
    } catch (e) {
      debugPrint('VideoPlane: no plane ($e)');
      return false;
    }
    final layer = shown?['layer'];
    if (layer is! int || layer == 0) {
      debugPrint('VideoPlane: no plane (no window yet)');
      return false;
    }
    // The texture path's cheaper steps off (cheaper HDR, 1920x1080), only
    // the decoder's skipping stays ([RenderSizeGuard]).
    await AppleTvRenderSize.capForPlane(player, true);
    _before.clear();
    for (final k in [...appleTvPlaneDrawing.keys, 'wid', 'vo']) {
      _before[k] = await _get(native, k);
    }
    _vidBefore = await _get(native, 'vid');
    final playing = (await _get(native, 'time-pos')).isNotEmpty;
    await _flagStarting(true);
    final step = AppLog.step('VideoPlane: mpv starting on the plane ($why)');
    _attached = player;
    _fitApplied = const {};
    _lastFit = null;
    for (final e in appleTvPlaneDrawing.entries) {
      await _set(native, e.key, e.value);
    }
    await _set(native, 'wid', '$layer');
    // mpv builds the new output with the next video it shows (at once for
    // a stream that already plays: one decoder restart).
    await _set(native, 'vo', 'gpu-next');
    debugPrint('VideoPlane: mpv switched to the plane for $why '
        '(${playing ? 'while playing' : 'before its stream'})');
    unawaited(_confirm(player, native, why, step, '${shown?['info'] ?? ''}'));
    return true;
  }

  /// Waits for mpv's first frame on the plane: then [showing]. A stream
  /// still opening has none yet: [startTimeout] counts from the first
  /// decoded picture (`video-params`), not from `time-pos`. A 4K MKV
  /// (LOG-Q857UL, Apple TV 1103) had `time-pos` 6.6 s before its first
  /// decoded frame: the plane gave up while it was still buffering and the
  /// whole episode played on the texture (10-bit to 8-bit, SDR, stretched).
  /// No frame [startTimeout] after one was decoded, or [movingTimeout] of
  /// playback moving without any = back to the texture for this player.
  ///
  /// A radio channel (sound, no video track: [RadioDetect.mpvAudioOnly])
  /// has nothing to draw: it never counts against the plane. Before, 12 s
  /// of one in the guide's preview (the last channel resumed at start)
  /// marked the preview's player failed, and every channel after it played
  /// on the texture for the rest of the run. Now the check waits, once a
  /// second, with the starting flag and step off (no Vulkan frame to
  /// crash on), and starts again with the next stream that has a picture
  /// (a zap on this player).
  static Future<void> _confirm(Player player, NativePlayer native, String why,
      int firstStep, String info) async {
    var step = firstStep;
    var began = DateTime.now();
    DateTime? decodedSince;
    DateTime? movingSince;
    var radio = false;
    while (identical(_attached, player) && !native.disposed) {
      // `vid=no` (a TV mode switch) also has no video track: not radio.
      final noPicture = await _get(native, 'vid') != 'no' &&
          RadioDetect.mpvAudioOnly(
              await _get(native, 'current-tracks/video/id'),
              await _get(native, 'audio-params/channel-count'));
      if (noPicture != radio) {
        radio = noPicture;
        if (radio) {
          AppLog.stepDone(step);
          await _flagStarting(false);
          debugPrint('VideoPlane: $why plays sound with no picture (radio): '
              'the plane waits for a picture');
        } else {
          await _flagStarting(true);
          step = AppLog.step('VideoPlane: mpv starting on the plane ($why, '
              'after a stream with no picture)');
          debugPrint('VideoPlane: $why has a picture again: checking the '
              'plane');
        }
      }
      if (radio) {
        began = DateTime.now();
        decodedSince = null;
        movingSince = null;
        await Future<void>.delayed(const Duration(seconds: 1));
        continue;
      }
      if (await _get(native, 'vo-configured') == 'yes' &&
          await _get(native, 'current-vo') == 'gpu-next') {
        AppLog.stepDone(step);
        showing.value = player;
        debugPrint('VideoPlane: on for $why after '
            '${DateTime.now().difference(began).inMilliseconds} ms '
            '($info; ${await _describe(native)})');
        _startWatch(player, native);
        // MoltenVK's own failures come with the first frames: the flag
        // stays a few seconds more.
        Timer(const Duration(seconds: 8), () {
          if (identical(_attached, player)) unawaited(_flagStarting(false));
        });
        return;
      }
      final now = DateTime.now();
      final width = int.tryParse(await _get(native, 'video-params/w')) ?? 0;
      if (width > 0) decodedSince ??= now;
      final moving = (await _get(native, 'time-pos')).isNotEmpty &&
          await _get(native, 'core-idle') == 'no' &&
          await _get(native, 'paused-for-cache') != 'yes';
      if (moving) {
        movingSince ??= now;
      } else {
        movingSince = null;
      }
      final verdict = planeVerdict(
          since: now.difference(began),
          decodedFor:
              decodedSince == null ? null : now.difference(decodedSince),
          movingFor: movingSince == null ? null : now.difference(movingSince));
      if (verdict != PlaneVerdict.wait) {
        AppLog.stepDone(step);
        final failed = verdict != PlaneVerdict.gaveUpOpening;
        if (failed) _failed[player] = true;
        final reason = switch (verdict) {
          PlaneVerdict.noFrameShown =>
            'a picture decoded ${startTimeout.inSeconds} s ago, none shown',
          PlaneVerdict.nothingDecoded =>
            'playing ${movingTimeout.inSeconds} s, no picture decoded',
          _ => 'nothing played for ${openTimeout.inSeconds} s',
        };
        debugPrint('VideoPlane: no picture on the plane ($reason; '
            '${await _describe(native)}): back to the texture'
            '${failed ? ' for this player' : ''}');
        await detach(player, why: 'no picture on the plane');
        await _flagStarting(false);
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    AppLog.stepDone(step);
  }

  /// Send log, once 10 s in: what reaches the TV. The size mpv draws at
  /// (`osd-dimensions`: a swapchain smaller than the screen is stretched
  /// by the system), what it sends (`video-target-params`: pq / bt.2020 =
  /// HDR to the TV, bt.1886 = tone-mapped to SDR, which a TV in Dolby
  /// Vision mode shows flat) and the stream's bit rate. Owner on 1106
  /// (LOG-LTBHA4): a 4K HDR episode on the plane, 0 dropped, "doesn't look
  /// like it's playing 4k".
  static Future<String> _output(NativePlayer native) async {
    Future<String> g(String k) => _get(native, k);
    final w = await g('osd-dimensions/w');
    final h = await g('osd-dimensions/h');
    final trc = await g('video-target-params/gamma');
    final prim = await g('video-target-params/primaries');
    final peak = await g('video-target-params/max-luma');
    final fmt = await g('video-target-params/pixelformat');
    final bits = double.tryParse(await g('video-bitrate'));
    final mbit = bits == null ? '?' : (bits / 1e6).toStringAsFixed(1);
    return 'drawn ${w.isEmpty ? '?' : w}x${h.isEmpty ? '?' : h}, to the TV '
        '${trc.isEmpty ? '?' : trc} / ${prim.isEmpty ? '?' : prim}'
        '${peak.isEmpty ? '' : ' peak $peak nits'}'
        '${fmt.isEmpty ? '' : ' $fmt'}, video $mbit Mbit/s';
  }

  /// Send log: what mpv draws with.
  static Future<String> _describe(NativePlayer native) async {
    final parts = <String>[];
    for (final k in [
      'current-vo',
      'hwdec-current',
      'video-params/pixelformat',
      'video-params/hw-pixelformat',
      'video-params/gamma',
      'video-params/primaries',
      'display-fps',
    ]) {
      final v = await _get(native, k);
      if (v.isNotEmpty) parts.add('${k.split('/').last} $v');
    }
    return parts.join(', ');
  }

  /// [player]'s picture back on the texture (Back to the guide's preview, a
  /// failed start).
  static Future<void> detach(Player player, {required String why}) =>
      _serial(() => _detach(player, why));

  static Future<void> _detach(Player player, String why) async {
    if (!identical(_attached, player)) return;
    _attached = null;
    _watch?.cancel();
    _watch = null;
    if (identical(showing.value, player)) showing.value = null;
    final native = player.platform;
    var result = '';
    if (native is NativePlayer && !native.disposed) {
      for (final (key, value) in planeDetachSteps(_before)) {
        await _set(native, key, value);
      }
      // An output that failed to start turned mpv's video off.
      if (await _get(native, 'vid') == 'no' && _vidBefore != 'no') {
        await _set(native, 'vid', _vidBefore.isEmpty ? 'auto' : _vidBefore);
        result = ', video turned on again';
      }
      result = ' -> ${await _get(native, 'current-vo')}$result';
      await AppleTvRenderSize.capForPlane(player, false);
    }
    _before.clear();
    _fitApplied = const {};
    _lastFit = null;
    await _hide();
    debugPrint('VideoPlane: off ($why)$result');
  }

  /// Every 10 s on the plane, for Send log: frames mpv presented late and
  /// dropped, and the graphics chip's time per frame (`vo-passes`, summed
  /// over the frame's passes; the first line names the costliest). Tells a
  /// chip too slow for the drawing from frame timing (1066, LOG-7DNXMK: TVA
  /// Sports 1080p60 dropped 3-12 of 600 frames per 10 s).
  static void _startWatch(Player player, NativePlayer native) {
    _watch?.cancel();
    double? lastLate;
    double? lastDrops;
    var first = true;
    _watch = Timer.periodic(const Duration(seconds: 10), (t) async {
      if (!identical(_attached, player) || native.disposed) {
        t.cancel();
        return;
      }
      final late =
          double.tryParse(await _get(native, 'vo-delayed-frame-count'));
      final drops = double.tryParse(await _get(native, 'frame-drop-count'));
      final count =
          int.tryParse(await _get(native, 'vo-passes/fresh/count')) ?? 0;
      var avg = 0.0;
      var peak = 0.0;
      final passes = <({String desc, double avg})>[];
      for (var i = 0; i < count && i < 32; i++) {
        final a =
            double.tryParse(await _get(native, 'vo-passes/fresh/$i/avg')) ?? 0;
        final p =
            double.tryParse(await _get(native, 'vo-passes/fresh/$i/peak')) ?? 0;
        avg += a;
        peak += p;
        if (first) {
          passes.add((
            desc: await _get(native, 'vo-passes/fresh/$i/desc'),
            avg: a,
          ));
        }
      }
      String delta(double? now, double? was) => now == null
          ? '?'
          : was == null || now < was
              ? '${now.round()}'
              : '+${(now - was).round()}';
      String ms(double ns) => (ns / 1e6).toStringAsFixed(1);
      var top = '';
      if (first && passes.isNotEmpty) {
        passes.sort((a, b) => b.avg.compareTo(a.avg));
        top =
            ': ${passes.take(4).map((p) => '${p.desc} ${ms(p.avg)}').join(', ')}';
      }
      debugPrint('VideoPlane: 10 s: late ${delta(late, lastLate)}, dropped '
          '${delta(drops, lastDrops)}'
          '${count == 0 ? '' : ', GPU per frame ${ms(avg)} ms (peak ${ms(peak)}, $count passes)$top'}'
          '${first ? ' · ${await _output(native)}' : ''}');
      // A channel change on the plane: its shape, for the picture mode.
      final last = _lastFit;
      if (last != null) {
        unawaited(applyFit(player, last.$1, last.$2, null));
      }
      lastLate = late;
      lastDrops = drops;
      first = false;
    });
  }

  /// The player closes (disposeDesktopPlayer): mpv lets go of the plane
  /// before it goes, so the next picture never shares it with this one.
  static Future<void> playerClosing(Player player) => _serial(() async {
        if (!identical(_attached, player)) return;
        _attached = null;
        _watch?.cancel();
        _watch = null;
        // A kept last picture ([holdLastPicture]): its holes stay clear and
        // the plane stays on screen until [endHold].
        final kept = identical(_held, player);
        if (identical(showing.value, player) && !kept) showing.value = null;
        final native = player.platform;
        if (native is NativePlayer && !native.disposed) {
          await _set(native, 'vid', 'no')
              .timeout(const Duration(seconds: 1), onTimeout: () {});
        }
        _before.clear();
        _fitApplied = const {};
        _lastFit = null;
        await _flagStarting(false);
        if (!kept) await _hide();
        debugPrint(kept
            ? 'VideoPlane: off (the player closed), its last picture stays '
                'on screen'
            : 'VideoPlane: off (the player closed)');
      });

  // ---- The last picture kept while AetherEngine takes over -------------

  /// mpv's last picture stays on screen while AetherEngine opens the
  /// stream mpv let go of (Automatic: a DV / HDR channel from the preview
  /// or one that turned out HDR in full screen; owner, 2026-12-12: "the
  /// picture didn't freeze it shows the logo"). The plane's Metal layer
  /// keeps the last frame mpv presented after mpv's output closes (no
  /// screenshot: HDR included); the plane goes full screen and stays put
  /// (no hole moves or hides it) until [endHold]. AetherEngine's own
  /// picture sits behind this plane (VesperAetherPlugin puts its container
  /// at the back of the window when it shows), so hiding the plane at its
  /// first frame reveals it.
  static final ValueNotifier<bool> holding = ValueNotifier(false);
  static Player? _held;
  static Timer? _holdTimer;

  /// No AetherEngine picture after this: the plane lets go anyway.
  static const holdLimit = Duration(seconds: 20);

  /// Where the kept picture goes each frame ([holdLastPicture]'s `follow`).
  static Rect? Function()? _holdFollow;

  /// Keeps [player]'s last picture; false when its picture isn't on the
  /// plane (texture, not Apple TV, not drawing yet). [follow]: the window
  /// rect it is drawn at, read after every frame (the full-screen player's
  /// video area: from the guide's preview, the picture slides in with the
  /// player's page instead of sitting full screen while the page's hole
  /// slides over it; owner's 1278 review). Null, or null from it (not laid
  /// out yet): full screen.
  static bool holdLastPicture(Player player,
      {required String why, Rect? Function()? follow}) {
    if (!identical(_attached, player) || !identical(showing.value, player)) {
      return false;
    }
    final screen = _screenRect();
    if (screen == null) return false;
    _held = player;
    _holdFollow = follow;
    holding.value = true;
    _holdTimer?.cancel();
    _holdTimer = Timer(
        holdLimit,
        () => endHold('no new picture after '
            '${holdLimit.inSeconds} s'));
    if (follow == null) {
      _sendFrame(screen, 0.0);
    } else {
      // Placed by [_afterFrame]: a page just pushed has no layout yet, and
      // full screen now would show the picture through the guide's preview
      // hole for a frame. Until then it stays where it was.
      _hook();
      SchedulerBinding.instance.scheduleFrame();
    }
    debugPrint('VideoPlane: last picture kept '
        '${follow == null ? 'full screen' : "on the player's video area"} '
        '(${screen.width.round()}x${screen.height.round()}, $why)');
    return true;
  }

  /// The window in logical points (what the plane's frames use), or null
  /// before there is one.
  static Rect? _screenRect() {
    final view = WidgetsBinding.instance.platformDispatcher.implicitView;
    if (view == null || view.devicePixelRatio <= 0) return null;
    final size = view.physicalSize / view.devicePixelRatio;
    if (size.isEmpty) return null;
    return Offset.zero & size;
  }

  static void _sendFrame(Rect rect, double radius) {
    _sentRect = rect;
    _onScreen = true;
    unawaited(_channel.invokeMethod<void>('VesperPlane.Frame', {
      'x': rect.left,
      'y': rect.top,
      'w': rect.width,
      'h': rect.height,
      'radius': radius,
    }).catchError((Object e) => debugPrint('VideoPlane: frame failed: $e')));
  }

  /// [_afterFrame] while a picture is kept: at [_holdFollow]'s rect, else
  /// full screen; never hidden (no hole shows a closed player).
  static void _placeHeld() {
    final rect = _holdFollow?.call() ?? _screenRect();
    if (rect == null || rect.isEmpty) return;
    if (rect != _sentRect || !_onScreen) _sendFrame(rect, 0.0);
  }

  /// The kept picture goes ([holdLastPicture]): AetherEngine's first frame,
  /// the screen closing, another player taking the plane, [holdLimit].
  static void endHold(String why) {
    final held = _held;
    if (held == null) return;
    _held = null;
    _holdFollow = null;
    _holdTimer?.cancel();
    _holdTimer = null;
    holding.value = false;
    if (identical(showing.value, held)) showing.value = null;
    _onScreen = false;
    _sentRect = null;
    unawaited(_hide());
    debugPrint('VideoPlane: last picture let go ($why)');
    SchedulerBinding.instance.scheduleFrame();
  }

  static Future<void> _hide() async {
    _onScreen = false;
    _sentRect = null;
    try {
      await _channel.invokeMethod('VesperPlane.Hide');
    } catch (_) {}
  }

  /// The picture mode on the plane ([planeFitProps]); only what changed.
  static Future<void> applyFit(
      Player player, VideoFit fit, Size pane, double? ratio) async {
    if (!identical(_attached, player)) return;
    final native0 = player.platform;
    if (native0 is! NativePlayer || native0.disposed) return;
    _lastFit = (fit, pane);
    // On the plane media_kit's video rect stays empty (its texture gets no
    // frames): mpv's own display aspect (1069: no picture mode zoomed,
    // owner). Read at most once a second (this runs after each frame).
    if (ratio == null || !ratio.isFinite || ratio <= 0) {
      final now = DateTime.now();
      if (!identical(_aspectOf, player) ||
          now.difference(_aspectAt) > const Duration(seconds: 1)) {
        _aspectOf = player;
        _aspectAt = now;
        _aspect = double.tryParse(await _get(native0, 'video-params/aspect'));
      }
      ratio = _aspect;
    }
    final props = planeFitProps(fit, pane, ratio);
    if (mapEquals(props, _fitApplied)) return;
    _fitApplied = props;
    final native = player.platform;
    if (native is! NativePlayer || native.disposed) return;
    for (final e in props.entries) {
      await _set(native, e.key, e.value);
    }
    debugPrint('VideoPlane: picture mode ${fit.name} '
        '(${ratio?.toStringAsFixed(3) ?? '?'} picture): '
        '${props.entries.map((e) => '${e.key} ${e.value}').join(', ')}');
  }

  /// The TV is about to change its mode for [player]'s stream
  /// ([AppleTvDisplayMatch]): mpv's video stops while it switches. Returns
  /// what gives the picture back, or null when [player] isn't on the plane.
  static Future<Future<void> Function()?> holdForModeSwitch(
      Player player) async {
    if (!identical(_attached, player)) return null;
    final native = player.platform;
    if (native is! NativePlayer || native.disposed) return null;
    var vid = await _get(native, 'vid');
    if (vid.isEmpty || vid == 'no') vid = 'auto';
    await _set(native, 'vid', 'no');
    // A switch the app doesn't survive turns the plane off for the next run
    // too, and names the moment in its log.
    await _flagStarting(true);
    final step = AppLog.step('VideoPlane: the TV switching its mode');
    final off = DateTime.now();
    debugPrint('VideoPlane: picture off while the TV switches');
    return () async {
      await _whenResumed();
      if (native.disposed) {
        AppLog.stepDone(step);
        await _flagStarting(false);
        return;
      }
      await _set(native, 'vid', vid);
      debugPrint('VideoPlane: picture back after the TV\'s switch '
          '(${DateTime.now().difference(off).inMilliseconds} ms off)');
      Timer(const Duration(seconds: 6), () {
        AppLog.stepDone(step);
        unawaited(_flagStarting(false));
      });
    };
  }

  /// [holdForModeSwitch] for whatever player the plane shows (the TV going
  /// back to its own mode after full screen, with the guide's preview on
  /// the plane).
  static Future<Future<void> Function()?> holdAttachedForModeSwitch() {
    final player = _attached;
    return player == null ? Future.value(null) : holdForModeSwitch(player);
  }

  // ---- Holes: where the plane shows ------------------------------------

  static final List<PlaneVideoState> _holes = [];
  static bool _hooked = false;
  static Rect? _sentRect;
  static bool _onScreen = false;

  static void registerHole(PlaneVideoState hole) {
    _holes.add(hole);
    _hook();
    SchedulerBinding.instance.scheduleFrame();
  }

  /// [_afterFrame] after every frame, from the first hole or kept picture.
  static void _hook() {
    if (_hooked) return;
    _hooked = true;
    // After the renderer's own callback: layout and paint are done.
    SchedulerBinding.instance.addPersistentFrameCallback(_afterFrame);
  }

  static void unregisterHole(PlaneVideoState hole) {
    _holes.remove(hole);
    SchedulerBinding.instance.scheduleFrame();
  }

  /// After each frame: the plane goes where the topmost visible hole of the
  /// player it shows is (the last registered wins: full screen over the
  /// guide's preview); no visible hole, it hides.
  static void _afterFrame(Duration _) {
    // A kept last picture follows the player's page ([holdLastPicture]).
    if (_held != null) {
      _placeHeld();
      return;
    }
    final player = showing.value;
    PlaneVideoState? top;
    if (player != null) {
      for (final hole in _holes.reversed) {
        if (identical(hole.player, player) && hole.visible) {
          top = hole;
          break;
        }
      }
    }
    final box = top?.box;
    if (top == null || box == null || !box.attached || !box.hasSize) {
      // Nothing shows the picture (a page covers the guide, Multiview): the
      // plane hides and the Flutter view is opaque again (cheaper for every
      // frame drawn meanwhile). The hole, back on screen, places it again.
      if (_onScreen) {
        _onScreen = false;
        _sentRect = null;
        unawaited(_hide());
      }
      return;
    }
    // Window points: through every transform above the hole (Apple TV
    // draws the app scaled up, TvCanvas).
    final rect = MatrixUtils.transformRect(
        box.getTransformTo(null), Offset.zero & box.size);
    if (rect != _sentRect || !_onScreen) {
      if (_sentRect?.size != rect.size || !_onScreen) {
        debugPrint('VideoPlane: at ${rect.width.round()}x${rect.height.round()}'
            ' ${rect.left.round()},${rect.top.round()} (${top.why})');
      }
      _sentRect = rect;
      _onScreen = true;
      unawaited(_channel.invokeMethod<void>('VesperPlane.Frame', {
        'x': rect.left,
        'y': rect.top,
        'w': rect.width,
        'h': rect.height,
        'radius': top.radius,
      }).catchError((Object e) => debugPrint('VideoPlane: frame failed: $e')));
    }
    // The picture mode: full screen's, fitted anywhere else.
    unawaited(applyFit(
        player!, top.fit ?? VideoFit.fit, rect.size, top.ratio?.call()));
  }

  /// Back from the background: once the TV settled (tvOS switches back to
  /// the app's mode then).
  static Future<void> whenDisplaySafe(DateTime since) =>
      AppleTvDisplayMatch.settled(
          maybeFrom: since, startWait: const Duration(milliseconds: 1500));

  static Future<void> _whenResumed() async {
    while (
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    await whenDisplaySafe(DateTime.now());
  }

  /// Tests: [player] on the plane, showing (a real one needs libmpv).
  @visibleForTesting
  static void debugAttach(Player player) {
    _attached = player;
    showing.value = player;
  }

  @visibleForTesting
  static void debugReset() {
    _held = null;
    _holdFollow = null;
    _sentRect = null;
    _onScreen = false;
    _holdTimer?.cancel();
    _holdTimer = null;
    holding.value = false;
    _attached = null;
    _watch?.cancel();
    _watch = null;
    _vidBefore = '';
    showing.value = null;
    _before.clear();
    _fitApplied = const {};
    _lastFit = null;
    _off = false;
    _checked = false;
    _queue = Future.value();
  }
}

/// What [AppleTvVideoPlane]'s start check decides each 100 ms.
enum PlaneVerdict {
  /// Keep waiting for the plane's first frame.
  wait,

  /// A picture was decoded [AppleTvVideoPlane.startTimeout] ago and the
  /// plane never showed it: texture for this player.
  noFrameShown,

  /// Playback moved [AppleTvVideoPlane.movingTimeout] without one decoded
  /// picture: texture for this player.
  nothingDecoded,

  /// Nothing decoded or moving for [AppleTvVideoPlane.openTimeout]: texture
  /// for now (the stream never opened), the plane may be tried again.
  gaveUpOpening,
}

/// [since] = since mpv switched to the plane; [decodedFor] = since the
/// first decoded picture (`video-params`), null = none yet; [movingFor] =
/// since playback last started moving, null = idle or waiting for its
/// cache. A `time-pos` alone never starts a countdown (LOG-Q857UL).
@visibleForTesting
PlaneVerdict planeVerdict(
    {required Duration since, Duration? decodedFor, Duration? movingFor}) {
  if (decodedFor != null) {
    return decodedFor > AppleTvVideoPlane.startTimeout
        ? PlaneVerdict.noFrameShown
        : PlaneVerdict.wait;
  }
  if (movingFor != null && movingFor > AppleTvVideoPlane.movingTimeout) {
    return PlaneVerdict.nothingDecoded;
  }
  return since > AppleTvVideoPlane.openTimeout
      ? PlaneVerdict.gaveUpOpening
      : PlaneVerdict.wait;
}
