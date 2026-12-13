// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../l10n/l10n.dart';
import '../models/channel.dart';
import '../services/playback_service.dart';
import '../services/tv_pip.dart';
import 'glass_menu.dart';
import 'tv_dialog_option.dart';

/// What the PiP panel chose.
class TvPipChoice {
  const TvPipChoice(this.corner, this.size, this.sound);

  final TvPipCorner corner;
  final TvPipSize size;
  final bool sound;
}

/// OK on the player's PiP tile (owner, 2026-12-13: "I wasn't asked which
/// corner"): the four corners as a 2x2, the last one used focused (OK twice
/// = start), Size and Sound under them. OK on a corner = that choice; Back =
/// nothing. Also the PiP tab's "Move to another corner" ([title]).
Future<TvPipChoice?> showTvPipPanel(BuildContext context,
    {required TvPipCorner corner,
    required TvPipSize size,
    required bool sound,
    String? title}) {
  return showGlassMenu<TvPipChoice>(
    context: context,
    builder: (context) => GlassMenuDialog(
      maxWidth: 380,
      title: Text(title ?? 'PiP', maxLines: 1, overflow: TextOverflow.ellipsis),
      children: [
        TvPipPanelBody(corner: corner, size: size, sound: sound),
      ],
    ),
  );
}

@visibleForTesting
class TvPipPanelBody extends StatefulWidget {
  const TvPipPanelBody(
      {super.key,
      required this.corner,
      required this.size,
      required this.sound});

  final TvPipCorner corner;
  final TvPipSize size;
  final bool sound;

  static ValueKey<String> cornerKey(TvPipCorner c) => ValueKey('pip-${c.name}');
  static ValueKey<String> sizeKey(TvPipSize s) =>
      ValueKey('pip-size-${s.name}');
  static ValueKey<String> soundKey(bool on) => ValueKey('pip-sound-$on');

  @override
  State<TvPipPanelBody> createState() => _TvPipPanelBodyState();
}

class _TvPipPanelBodyState extends State<TvPipPanelBody> {
  late TvPipSize _size = widget.size;
  late bool _sound = widget.sound;

  // Rows the remote walks with explicit moves (§10: default traversal is
  // unreliable across rows of different widths).
  final _corners = {for (final c in TvPipCorner.values) c: FocusNode()};
  final _sizes = {for (final s in TvPipSize.values) s: FocusNode()};
  final _sounds = {false: FocusNode(), true: FocusNode()};

  late final List<List<FocusNode>> _rows = [
    [_corners[TvPipCorner.topLeft]!, _corners[TvPipCorner.topRight]!],
    [_corners[TvPipCorner.bottomLeft]!, _corners[TvPipCorner.bottomRight]!],
    [for (final s in TvPipSize.values) _sizes[s]!],
    [_sounds[false]!, _sounds[true]!],
  ];

  @override
  void dispose() {
    for (final row in _rows) {
      for (final n in row) {
        n.dispose();
      }
    }
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    var row = -1, col = -1;
    for (var r = 0; r < _rows.length && row < 0; r++) {
      final c = _rows[r].indexWhere((n) => n.hasFocus);
      if (c >= 0) (row, col) = (r, c);
    }
    if (row < 0) return KeyEventResult.ignored;
    FocusNode? to;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.arrowLeft && col > 0) {
      to = _rows[row][col - 1];
    } else if (k == LogicalKeyboardKey.arrowRight &&
        col < _rows[row].length - 1) {
      to = _rows[row][col + 1];
    } else if (k == LogicalKeyboardKey.arrowUp && row > 0) {
      to = _near(row - 1, row, col);
    } else if (k == LogicalKeyboardKey.arrowDown && row < _rows.length - 1) {
      to = _near(row + 1, row, col);
    } else if (k == LogicalKeyboardKey.arrowLeft ||
        k == LogicalKeyboardKey.arrowRight ||
        k == LogicalKeyboardKey.arrowUp ||
        k == LogicalKeyboardKey.arrowDown) {
      return KeyEventResult.handled; // the panel's edge: stays
    }
    if (to == null) return KeyEventResult.ignored;
    to.requestFocus();
    return KeyEventResult.handled;
  }

  /// The button of row [to] under the focused one of row [from].
  FocusNode _near(int to, int from, int col) {
    final a = _rows[from].length, b = _rows[to].length;
    final i = a == b ? col : ((col + 0.5) * b / a).floor().clamp(0, b - 1);
    return _rows[to][i];
  }

  @override
  Widget build(BuildContext context) {
    Widget corner(TvPipCorner c) => _PanelButton(
          key: TvPipPanelBody.cornerKey(c),
          node: _corners[c]!,
          autofocus: c == widget.corner,
          selected: c == widget.corner,
          onPressed: () =>
              Navigator.of(context).pop(TvPipChoice(c, _size, _sound)),
          child: _CornerPicture(c),
        );
    Widget size(TvPipSize s, String label) => _PanelButton(
          key: TvPipPanelBody.sizeKey(s),
          node: _sizes[s]!,
          selected: s == _size,
          onPressed: () => setState(() => _size = s),
          child: Text(label,
              style:
                  const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        );
    Widget sound(bool on) => _PanelButton(
          key: TvPipPanelBody.soundKey(on),
          node: _sounds[on]!,
          selected: on == _sound,
          onPressed: () => setState(() => _sound = on),
          child: Text(on ? tr('Sound on') : tr('Sound off'),
              style: const TextStyle(fontSize: 14)),
        );
    const gap = SizedBox(width: 10, height: 10);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              corner(TvPipCorner.topLeft),
              gap,
              corner(TvPipCorner.topRight),
            ]),
            gap,
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              corner(TvPipCorner.bottomLeft),
              gap,
              corner(TvPipCorner.bottomRight),
            ]),
            const SizedBox(height: 14),
            Text(tr('Size'),
                style: const TextStyle(fontSize: 13, color: Colors.white70)),
            const SizedBox(height: 6),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              size(TvPipSize.small, 'S'),
              gap,
              size(TvPipSize.medium, 'M'),
              gap,
              size(TvPipSize.large, 'L'),
            ]),
            const SizedBox(height: 12),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              sound(false),
              gap,
              sound(true),
            ]),
          ],
        ),
      ),
    );
  }
}

class _PanelButton extends StatelessWidget {
  const _PanelButton(
      {super.key,
      required this.node,
      required this.onPressed,
      required this.child,
      this.selected = false,
      this.autofocus = false});

  final FocusNode node;
  final VoidCallback onPressed;
  final Widget child;
  final bool selected;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return ListenableBuilder(
      listenable: node,
      builder: (context, _) {
        final focused = node.hasFocus;
        return Material(
          type: MaterialType.transparency,
          child: InkWell(
            focusNode: node,
            autofocus: autofocus,
            onTap: onPressed,
            borderRadius: BorderRadius.circular(10),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                color: focused
                    ? accent.withValues(alpha: 0.85)
                    : Colors.white.withValues(alpha: selected ? 0.16 : 0.06),
                border: Border.all(
                    color: focused
                        ? Colors.white
                        : selected
                            ? accent
                            : Colors.white24,
                    width: focused || selected ? 2 : 1),
              ),
              child: DefaultTextStyle.merge(
                style: TextStyle(color: focused ? Colors.black : Colors.white),
                child: IconTheme.merge(
                  data: IconThemeData(
                      color: focused ? Colors.black : Colors.white),
                  child: child,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// A small screen with the window in corner [c].
class _CornerPicture extends StatelessWidget {
  const _CornerPicture(this.c);

  final TvPipCorner c;

  @override
  Widget build(BuildContext context) {
    final color = DefaultTextStyle.of(context).style.color ?? Colors.white;
    final top = c == TvPipCorner.topLeft || c == TvPipCorner.topRight;
    final left = c == TvPipCorner.topLeft || c == TvPipCorner.bottomLeft;
    return Semantics(
      label: switch (c) {
        TvPipCorner.topLeft => tr('Top left'),
        TvPipCorner.topRight => tr('Top right'),
        TvPipCorner.bottomLeft => tr('Bottom left'),
        TvPipCorner.bottomRight => tr('Bottom right'),
      },
      child: Container(
        width: 84,
        height: 47,
        decoration: BoxDecoration(
          border: Border.all(color: color.withValues(alpha: 0.7), width: 1.5),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Align(
          alignment: Alignment(left ? -1 : 1, top ? -1 : 1),
          child: Container(
            margin: const EdgeInsets.all(4),
            width: 30,
            height: 17,
            decoration: BoxDecoration(
                color: color, borderRadius: BorderRadius.circular(2)),
          ),
        ),
      ),
    );
  }
}

/// The guide's preview box while its channel plays in the PiP window: the
/// channel's logo and "Playing in PiP" (OK there = full screen again).
class TvPipPlaceholder extends StatelessWidget {
  const TvPipPlaceholder({super.key, this.channel});

  final Channel? channel;

  @override
  Widget build(BuildContext context) {
    final logo = channel?.logoUrl;
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (logo != null && logo.isNotEmpty)
                  Image.network(logo,
                      width: 120,
                      height: 60,
                      fit: BoxFit.contain,
                      // Decoded at its size: some logos are huge.
                      cacheWidth: 240,
                      errorBuilder: (_, __, ___) => const Icon(
                          Icons.picture_in_picture_alt,
                          size: 40,
                          color: Colors.white70))
                else
                  const Icon(Icons.picture_in_picture_alt,
                      size: 40, color: Colors.white70),
                const SizedBox(height: 10),
                Text(tr('Playing in PiP'),
                    style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: Colors.white)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The PiP tab's menu while the window floats: Full screen, Move to another
/// corner, Sound on / off, Close PiP. [keepsLive]: the page it's opened on
/// shows a live channel that plays on.
Future<void> showTvPipMenu(BuildContext context,
    {required Future<void> Function(Channel channel) fullScreen,
    bool keepsLive = true}) async {
  final pip = TvPip.instance;
  final channel = pip.floating.value;
  if (channel == null) return;
  final pick = await showGlassMenu<String>(
    context: context,
    builder: (context) => GlassMenuDialog(
      maxWidth: 380,
      title: Text('PiP · ${channel.name}',
          maxLines: 1, overflow: TextOverflow.ellipsis),
      children: [
        TvDialogOption(
          autofocus: true,
          onPressed: () => Navigator.of(context).pop('full'),
          child: Text(tr('Full screen')),
        ),
        TvDialogOption(
          onPressed: () => Navigator.of(context).pop('move'),
          child: Text(tr('Move to another corner')),
        ),
        TvDialogOption(
          onPressed: () => Navigator.of(context).pop('sound'),
          child: Text(pip.soundNow ? tr('Sound off') : tr('Sound on')),
        ),
        TvDialogOption(
          onPressed: () => Navigator.of(context).pop('close'),
          child: Text(tr('Close PiP')),
        ),
      ],
    ),
  );
  if (!context.mounted || pip.floating.value?.id != channel.id) return;
  switch (pick) {
    case 'full':
      await fullScreen(channel);
    case 'move':
      final choice = await showTvPipPanel(context,
          corner: pip.corner,
          size: pip.size,
          sound: pip.soundNow,
          title: tr('Move to another corner'));
      if (choice != null) {
        await pip.move(choice.corner, choice.size);
        await pip.setSound(choice.sound);
      }
    case 'sound':
      await pip.setSound(!pip.soundNow);
    case 'close':
      // A live channel carries on in the guide's preview; a movie stops (it
      // only plays full screen).
      final carriesOn = channel.isLive && keepsLive;
      final playback = context.read<PlaybackService>();
      final resumeTo = playback.catchup?.live ?? channel;
      await pip.end('Close PiP in VesperTV',
          handBack: carriesOn, stop: !carriesOn);
      if (channel.isLive && !carriesOn) {
        playback.setPendingResumeChannel(resumeTo);
      }
  }
}
