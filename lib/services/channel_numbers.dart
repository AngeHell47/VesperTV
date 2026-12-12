import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../models/channel.dart';
import 'remote_buttons.dart';

/// Channel numbers: the provider's own (Xtream `num`, M3U `tvg-chno`) or the
/// playlist editor's (`Channel.numberOverride`), and
/// the remote's number keys (Settings > Appearance > Live TV > Your
/// provider's channel numbers, off by default; di5cord20 on Discord,
/// 2026-12-02: "honour channel numbers from providers ... key them in to
/// change channels"). The owner's Tuliprox sends a distinct `num` for
/// every live channel; its M3U output has no `tvg-chno`.
class ChannelNumbers {
  ChannelNumbers._();

  static List<Channel>? _scanned;
  static bool _scannedAny = false;

  /// The playlist editor's numbers changed (`PlaylistEdits.numbers`, stamped
  /// in place on the channels): the next look scans again, even for a list
  /// it already scanned.
  static void forget() {
    _scanned = null;
    _measured = null;
  }

  /// Whether any channel of [list] has the provider's number. One scan per
  /// list (the guide asks on every build).
  static bool anyNumbered(List<Channel> list) {
    if (identical(list, _scanned)) return _scannedAny;
    _scanned = list;
    return _scannedAny = list.any((c) => c.number != null);
  }

  /// The number shown before row [index] of [list] in the guide: with the
  /// provider's numbers on, the channel's own (a list without any counts its
  /// rows, so typing the number shown still works); else the row's place
  /// when Channel numbers is on.
  static int? shown(List<Channel> list, int index,
      {required bool provider, required bool positions}) {
    if (provider) {
      return anyNumbered(list) ? list[index].number : index + 1;
    }
    return positions ? index + 1 : null;
  }

  static List<Channel>? _measured;
  static int _measuredDigits = 0;

  /// Digits of the widest number [shown] gives for [list] (one scan per
  /// list, like [anyNumbered]).
  static int widestDigits(List<Channel> list, {required bool provider}) {
    if (!provider || !anyNumbered(list)) return '${list.length}'.length;
    if (identical(list, _measured)) return _measuredDigits;
    var widest = 0;
    for (final c in list) {
      final n = c.number;
      if (n != null && n > widest) widest = n;
    }
    _measured = list;
    return _measuredDigits = '$widest'.length;
  }

  /// The channel typed number [n] names: in the list on screen [shown]
  /// first (by its own numbers, or by place when none of it is numbered,
  /// as the guide shows it), then any visible live channel [all] with that
  /// number, [playlistId]'s first when two playlists use it.
  static Channel? find(int n,
      {required List<Channel> shown,
      required List<Channel> Function() all,
      String? playlistId}) {
    if (n <= 0) return null;
    if (anyNumbered(shown)) {
      for (final c in shown) {
        if (c.number == n) return c;
      }
    } else if (n <= shown.length) {
      return shown[n - 1];
    }
    Channel? first;
    for (final c in all()) {
      if (c.number != n) continue;
      if (playlistId == null || c.playlistId == playlistId) return c;
      first ??= c;
    }
    return first;
  }
}

/// A screen that takes the number keys while it is on top: the full-screen
/// players and the TV home's Live TV tab.
abstract interface class ChannelNumberTarget {
  /// Numbers change channel now (the setting on, its route on top, a live
  /// channel or the Live TV tab, nothing open over it).
  bool get takesNumbers;

  /// The list on screen or being zapped through: its numbers come first.
  List<Channel> get numberedList;

  /// Every live channel the viewer can see, every playlist.
  List<Channel> allNumbered();

  /// The playlist playing: its channel wins a number two playlists share.
  String? get numberPlaylistId;

  void playNumbered(Channel channel);
}

/// What the number box shows ([ChannelNumberKeys.entry]).
class ChannelNumberEntry {
  const ChannelNumberEntry(this.digits, {this.channel, this.missing = false});

  final String digits;

  /// The channel those digits name so far.
  final Channel? channel;

  /// Typed and nothing has that number ("No channel 105").
  final bool missing;
}

/// The remote's number keys: digits gather in a box at the top right, and
/// 2 s after the last one (or OK) the channel with that number plays. Back
/// or any other key forgets them. A [FocusManager] early handler like
/// [RemoteButtons], so a digit never reaches the focused row or button and
/// OK while typing doesn't also press what is focused. Keys pass through
/// while a text field has the cursor, a learned remote button uses them,
/// or no screen takes numbers.
class ChannelNumberKeys {
  ChannelNumberKeys._();

  static final instance = ChannelNumberKeys._();

  /// How long the box waits for another digit.
  static const wait = Duration(seconds: 2);

  /// How long "No channel 105" stays.
  static const missingFor = Duration(seconds: 2);

  static const maxDigits = 6;

  /// False while the splash or Who's watching shows.
  bool Function() isActive = () => true;

  final _targets = <ChannelNumberTarget>[];
  void register(ChannelNumberTarget t) => _targets.add(t);
  void unregister(ChannelNumberTarget t) {
    _targets.remove(t);
    if (_typingFor == t) _clear();
  }

  final entry = ValueNotifier<ChannelNumberEntry?>(null);

  String _digits = '';
  ChannelNumberTarget? _typingFor;
  Timer? _timer;

  /// Keys whose press was taken: their repeats and release are too.
  final _taken = <PhysicalKeyboardKey>{};

  FocusManager? _installedOn;

  /// Once, at the app root (once per FocusManager: tests get a new one).
  void install() {
    final manager = FocusManager.instance;
    if (identical(_installedOn, manager)) return;
    _installedOn = manager;
    manager.addEarlyKeyEventHandler(
        (e) => handle(e) ? KeyEventResult.handled : KeyEventResult.ignored);
  }

  static final _digitKeys = <LogicalKeyboardKey, int>{
    LogicalKeyboardKey.digit0: 0,
    LogicalKeyboardKey.digit1: 1,
    LogicalKeyboardKey.digit2: 2,
    LogicalKeyboardKey.digit3: 3,
    LogicalKeyboardKey.digit4: 4,
    LogicalKeyboardKey.digit5: 5,
    LogicalKeyboardKey.digit6: 6,
    LogicalKeyboardKey.digit7: 7,
    LogicalKeyboardKey.digit8: 8,
    LogicalKeyboardKey.digit9: 9,
    LogicalKeyboardKey.numpad0: 0,
    LogicalKeyboardKey.numpad1: 1,
    LogicalKeyboardKey.numpad2: 2,
    LogicalKeyboardKey.numpad3: 3,
    LogicalKeyboardKey.numpad4: 4,
    LogicalKeyboardKey.numpad5: 5,
    LogicalKeyboardKey.numpad6: 6,
    LogicalKeyboardKey.numpad7: 7,
    LogicalKeyboardKey.numpad8: 8,
    LogicalKeyboardKey.numpad9: 9,
  };

  static final _okKeys = {
    LogicalKeyboardKey.select,
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
  };

  static final _backKeys = {
    LogicalKeyboardKey.escape,
    LogicalKeyboardKey.goBack,
    LogicalKeyboardKey.browserBack,
  };

  /// A text field has the cursor: digits are typed into it.
  static bool get _typingInField =>
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorStateOfType<EditableTextState>() !=
      null;

  ChannelNumberTarget? get _target {
    for (final t in _targets.reversed) {
      if (t.takesNumbers) return t;
    }
    return null;
  }

  /// True when the key was taken.
  bool handle(KeyEvent event) {
    final physical = event.physicalKey;
    if (event is KeyUpEvent) return _taken.remove(physical);
    if (event is KeyRepeatEvent) return _taken.contains(physical);
    if (event is! KeyDownEvent) return false;
    final key = event.logicalKey;
    final digit = _digitKeys[key];
    if (_digits.isNotEmpty && digit == null) {
      if (_okKeys.contains(key)) {
        _taken.add(physical);
        _commit();
        return true;
      }
      // Back forgets the digits, the rest of a press too; any other key
      // forgets them and does what it does.
      final back = _backKeys.contains(key);
      _clear();
      if (back) _taken.add(physical);
      return back;
    }
    if (digit == null) return false;
    final buttons = RemoteButtons.instance;
    if (!isActive() ||
        buttons.learning != null ||
        buttons.bindingFor(key.keyId) != null ||
        _typingInField) {
      return false;
    }
    final target = _target;
    if (target == null) {
      _clear();
      return false;
    }
    _taken.add(physical);
    if (_typingFor != target) _digits = '';
    _typingFor = target;
    // A leading 0 counts for nothing ("07" = 7).
    if (_digits.isEmpty && digit == 0) {
      _show(const ChannelNumberEntry('0'));
      _restartTimer();
      return true;
    }
    _digits = '$_digits$digit';
    final n = int.parse(_digits);
    _show(ChannelNumberEntry(_digits, channel: _find(target, n)));
    if (_digits.length >= maxDigits) {
      _commit();
    } else {
      _restartTimer();
    }
    return true;
  }

  Channel? _find(ChannelNumberTarget target, int n) => ChannelNumbers.find(n,
      shown: target.numberedList,
      all: target.allNumbered,
      playlistId: target.numberPlaylistId);

  void _restartTimer() {
    _timer?.cancel();
    _timer = Timer(wait, _commit);
  }

  void _commit() {
    _timer?.cancel();
    _timer = null;
    final target = _typingFor;
    final digits = _digits;
    _digits = '';
    _typingFor = null;
    final n = int.tryParse(digits) ?? 0;
    if (target == null || n <= 0) {
      entry.value = null;
      return;
    }
    if (!target.takesNumbers) {
      entry.value = null;
      return;
    }
    final channel = _find(target, n);
    if (channel == null) {
      debugPrint('ChannelNumbers: no channel $n');
      final missing = ChannelNumberEntry(digits, missing: true);
      entry.value = missing;
      _timer = Timer(missingFor, () {
        if (identical(entry.value, missing)) entry.value = null;
      });
      return;
    }
    debugPrint('ChannelNumbers: $n -> ${channel.id}');
    entry.value = null;
    target.playNumbered(channel);
  }

  void _show(ChannelNumberEntry e) => entry.value = e;

  void _clear() {
    _timer?.cancel();
    _timer = null;
    _digits = '';
    _typingFor = null;
    entry.value = null;
  }

  @visibleForTesting
  void debugReset() {
    _clear();
    _targets.clear();
    _taken.clear();
    isActive = () => true;
  }
}
