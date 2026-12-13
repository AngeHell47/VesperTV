// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import '../widgets/vesper_keyboard.dart';
import 'app_log.dart';
import 'remote_assist/assist_host.dart';

/// An arrow that keeps coming, in Send log: repeating for over 5 s, or a
/// long fast run of new presses of the same arrow. Evilmaggot (onn 4K Pro,
/// 2026-12-13): "the controller locked up and was stuck going left" while
/// typing on VesperTV's keyboard; nothing in VesperTV sends arrows by
/// itself, and nothing said who did. Only looks, never takes a key.
///
/// One line when it starts, one when it ends:
/// `KeyFlood: Left keeps coming for 5.0 s: 92 repeats, 0 new presses, ...`
/// Holding Up / Down through a list is normal use: up to [longHold] only
/// its end is logged, once per run of the app.
class KeyFloodLog {
  KeyFloodLog(
      {void Function(String line)? log,
      Future<String> Function()? device,
      DateTime Function()? now})
      : _log = log ?? AppLog.add,
        _device = device ?? _androidDevice,
        _now = now ?? DateTime.now;

  static KeyFloodLog? _running;

  /// Starts listening (once the UI is up; TV boxes).
  static void begin() {
    if (_running != null) return;
    final log = _running = KeyFloodLog();
    HardwareKeyboard.instance.addHandler(log.handle);
  }

  final void Function(String line) _log;
  final Future<String> Function() _device;
  final DateTime Function() _now;

  /// From here a run is worth a line.
  static const floodAfter = Duration(seconds: 5);

  /// An Up / Down hold outside VesperTV's keyboard is a list until here.
  static const longHold = Duration(seconds: 20);

  /// A new press this soon after a release goes on with the run (a remote
  /// that sends a hold as separate presses, or a stuck one).
  static const pressGap = Duration(milliseconds: 150);

  /// No event for this long with the key still down: its release was lost.
  static const silence = Duration(milliseconds: 1500);

  /// Full runs logged per run of the app.
  static const maxRuns = 4;

  static final _names = {
    LogicalKeyboardKey.arrowUp: 'Up',
    LogicalKeyboardKey.arrowDown: 'Down',
    LogicalKeyboardKey.arrowLeft: 'Left',
    LogicalKeyboardKey.arrowRight: 'Right',
  };

  LogicalKeyboardKey? _key;
  DateTime _from = DateTime(0);
  DateTime _last = DateTime(0);
  int _repeats = 0, _presses = 0;
  bool _started = false;
  Timer? _end;

  int _runs = 0;
  bool _listHoldSaid = false;

  /// A HardwareKeyboard handler: every key event, before anything else.
  bool handle(KeyEvent event) {
    final key = event.logicalKey;
    if (!_names.containsKey(key)) return false;
    if (event is KeyUpEvent) {
      if (key == _key) _endAfter(pressGap, 'let go');
      return false;
    }
    final now = _now();
    if (key != _key) {
      _finish('another arrow');
      _key = key;
      _from = now;
    }
    _last = now;
    event is KeyRepeatEvent ? _repeats++ : _presses++;
    _endAfter(silence, 'no release came');
    if (!_started && _length >= (_listHold ? longHold : floodAfter)) {
      _started = true;
      if (++_runs <= maxRuns) unawaited(_sayStart());
    }
    return false;
  }

  Duration get _length => _last.difference(_from);

  /// Up / Down with no keyboard open: going through a list.
  bool get _listHold =>
      !VesperKeyboard.isOpen &&
      (_key == LogicalKeyboardKey.arrowUp ||
          _key == LogicalKeyboardKey.arrowDown);

  String get _counts => '$_repeats repeats, $_presses new presses';

  static String _seconds(Duration d) =>
      '${(d.inMilliseconds / 1000).toStringAsFixed(1)} s';

  Future<void> _sayStart() async {
    final line = '${_names[_key]} keeps coming for ${_seconds(_length)}: '
        '$_counts, VesperTV keyboard ${VesperKeyboard.isOpen ? 'open' : 'closed'}, '
        'Remote assistance ${AssistHost.instance.active ? 'on' : 'off'}';
    var device = 'unknown';
    try {
      device = await _device().timeout(const Duration(seconds: 1));
    } catch (_) {
      // Another platform, or no answer: the line still goes out.
    }
    _log('KeyFlood: $line, from $device');
  }

  void _endAfter(Duration wait, String why) {
    _end?.cancel();
    _end = Timer(wait, () => _finish(why));
  }

  void _finish(String why) {
    _end?.cancel();
    _end = null;
    final key = _key;
    if (key == null) return;
    if (_started) {
      if (_runs <= maxRuns) {
        _log('KeyFlood: ${_names[key]} ended after ${_seconds(_length)} '
            '($why): $_counts');
      }
    } else if (_length >= floodAfter && _listHold && !_listHoldSaid) {
      _listHoldSaid = true;
      _log('KeyFlood: ${_names[key]} held ${_seconds(_length)} ($_counts)');
    }
    _key = null;
    _repeats = 0;
    _presses = 0;
    _started = false;
  }

  /// The input device of the last arrow Android gave the window, and how
  /// late it came (a busy main thread plays presses back later).
  static Future<String> _androidDevice() async {
    if (!Platform.isAndroid) return 'this device';
    return await const MethodChannel('com.nox.nox_iptv/device_type')
            .invokeMethod<String>('lastArrow') ??
        'unknown';
  }
}
