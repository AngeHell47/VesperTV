// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../utils/app_store.dart';
import '../../services/music/music_server_catalog.dart';
import '../../l10n/l10n.dart';
import '../../services/app_preferences.dart';
import '../../services/music/music_look.dart';
import '../../services/music/music_models.dart';
import '../../services/music/music_player.dart';
import '../../utils/desktop_platform.dart';
import '../../widgets/desktop_row_scroller.dart';
import '../../widgets/hold_to_activate.dart';

/// V-Musik's look (owner's Square screenshots, 2026-12-04): black, big
/// titles, square artwork with soft corners, the app's gold for focus.
class MusicStyle {
  MusicStyle._();

  static const background = Color(0xFF050505);
  static const card = Color(0xFF161616);
  static const muted = Color(0xFF9A9A9A);
  static const corner = 14.0;

  static TextStyle shelfTitle(BuildContext context, {bool tv = false}) =>
      TextStyle(
          fontSize: tv ? 26 : 28,
          fontWeight: FontWeight.w600,
          color: Colors.white,
          height: 1.1);

  static const kicker = TextStyle(
      fontSize: 12.5,
      letterSpacing: 1.1,
      fontWeight: FontWeight.w500,
      color: muted);
}

/// A song's / album's picture, decoded at the size it's shown.
class MusicArt extends StatelessWidget {
  const MusicArt({
    super.key,
    required this.url,
    required this.size,
    this.round = false,
    this.radius = 8,
    this.icon = Icons.music_note,
  });

  final String? url;
  final double size;
  final bool round;
  final double radius;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final placeholder = Container(
      width: size,
      height: size,
      color: MusicStyle.card,
      alignment: Alignment.center,
      child: Icon(icon, color: Colors.white24, size: size * 0.4),
    );
    final link = url;
    final image = link == null
        ? placeholder
        : CachedNetworkImage(
            // Their own cache: V-Musik settings > Storage measures / clears it.
            cacheManager: MusicCovers.cache,
            imageUrl: _sized(link, (size * dpr).round()),
            width: size,
            height: size,
            fit: BoxFit.cover,
            memCacheWidth: (size * dpr).round(),
            fadeInDuration: const Duration(milliseconds: 150),
            placeholder: (_, __) => placeholder,
            errorWidget: (_, __, ___) => placeholder,
          );
    return round
        ? ClipOval(child: image)
        : ClipRRect(borderRadius: BorderRadius.circular(radius), child: image);
  }

  /// YouTube Music's pictures come in any size by their link (`=w..-h..`).
  static String _sized(String url, int px) {
    final want = math.max(60, math.min(1200, px));
    final sized = RegExp(r'=w\d+-h\d+');
    return sized.hasMatch(url)
        ? url.replaceFirst(sized, '=w$want-h$want')
        : url;
  }
}

/// A remote / mouse / touch target with V-Musik's focus ring: OK or a tap
/// runs [onTap], holding OK (or a long press) [onHold]. Brings itself on
/// screen when the remote lands on it (a jump: CLAUDE.md §10).
class MusicTile extends StatefulWidget {
  const MusicTile({
    super.key,
    required this.builder,
    required this.onTap,
    this.onHold,
    this.focusNode,
    this.autofocus = false,
    this.radius = MusicStyle.corner,
    this.onFocus,
    this.padding = EdgeInsets.zero,
    this.plainFocus = false,
  });

  /// No gold ring: the [builder] shows focus itself (Now playing's TV band).
  final bool plainFocus;

  final Widget Function(BuildContext context, bool focused) builder;
  final VoidCallback onTap;
  final VoidCallback? onHold;
  final FocusNode? focusNode;
  final bool autofocus;
  final double radius;
  final VoidCallback? onFocus;
  final EdgeInsets padding;

  @override
  State<MusicTile> createState() => _MusicTileState();
}

class _MusicTileState extends State<MusicTile> {
  bool _focused = false;

  void _onFocus(bool focused) {
    if (focused == _focused) return;
    setState(() => _focused = focused);
    if (!focused) return;
    widget.onFocus?.call();
    Scrollable.ensureVisible(context,
        alignment: 0.5,
        duration: Duration.zero,
        alignmentPolicy: ScrollPositionAlignmentPolicy.explicit);
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return RepaintBoundary(
      child: HoldToActivate(
        onTap: widget.onTap,
        onHold: widget.onHold,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            focusNode: widget.focusNode,
            autofocus: widget.autofocus,
            onTap: widget.onTap,
            onLongPress: widget.onHold,
            onFocusChange: _onFocus,
            borderRadius: BorderRadius.circular(widget.radius),
            focusColor: Colors.transparent,
            hoverColor: Colors.white10,
            child: Container(
              padding: widget.padding,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(widget.radius),
                border: Border.all(
                    color: _focused && !widget.plainFocus
                        ? accent
                        : Colors.transparent,
                    width: 2.5),
                color: _focused && !widget.plainFocus
                    ? accent.withValues(alpha: 0.12)
                    : Colors.transparent,
              ),
              child: widget.builder(context, _focused),
            ),
          ),
        ),
      ),
    );
  }
}

/// A row's place in its page for the remote: its focus nodes and the card
/// it was last on ([MusicRows] moves between rows to it).
class MusicRowHandle {
  MusicRowHandle(this.key);

  final String key;
  final _nodes = <int, FocusNode>{};
  int last = 0;
  ScrollController? scroll;

  /// Each card's width + gap, for a jump to a card not built yet.
  double extent = 0;

  /// How many stops the row has, set by a lazy row (a shelf builds only
  /// the cards on screen); else the stops built so far.
  int? count;

  FocusNode node(int i) =>
      _nodes.putIfAbsent(i, () => FocusNode(debugLabel: 'music-$key-$i'));

  bool get hasFocus => _nodes.values.any((n) => n.hasFocus);

  /// A node is on screen only while its widget is: Flutter never clears a
  /// node's context when its widget goes (a card scrolled out of its lazy
  /// row kept answering "built": CLAUDE.md §10, LOG-HH6T7J).
  static bool _built(FocusNode n) => n.context?.mounted ?? false;

  /// Something on screen to land on (a text-only row has none).
  bool get canFocus => _nodes.values.any(_built);

  int get size =>
      count ?? (_nodes.isEmpty ? 0 : _nodes.keys.reduce(math.max) + 1);

  /// The stop that has focus, if any.
  int? get focused {
    for (final e in _nodes.entries) {
      if (e.value.hasFocus) return e.key;
    }
    return null;
  }

  void focus() {
    final node = this.node(last);
    if (_built(node)) {
      node.requestFocus();
      return;
    }
    final scroll = this.scroll;
    if (scroll != null && scroll.hasClients) {
      scroll.jumpTo(math.min(scroll.position.maxScrollExtent,
          math.max(0, last * extent - extent)));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_built(node)) {
          node.requestFocus();
        } else {
          _nearestBuilt()?.requestFocus();
        }
      });
      WidgetsBinding.instance.scheduleFrame();
      return;
    }
    // A node that isn't in the tree would take focus whenever its widget
    // comes back: a jump nobody asked for. The nearest one built instead.
    _nearestBuilt()?.requestFocus();
  }

  FocusNode? _nearestBuilt() {
    FocusNode? best;
    var gap = 1 << 30;
    for (final e in _nodes.entries) {
      final d = (e.key - last).abs();
      if (d < gap && _built(e.value)) {
        best = e.value;
        gap = d;
      }
    }
    return best;
  }

  /// Left (-1) / Right (+1) along the row, from the stop with focus; the
  /// ends keep the remote where it is (Flutter's own direction search went
  /// on to the nearest card of another row: the Songs grid, "a random spot",
  /// owner 2026-12-05). False when nothing of this row has focus.
  bool step(int by) {
    final at = focused;
    if (at == null) return false;
    final to = at + by;
    if (to < 0 || to >= size) return true;
    last = to;
    focus();
    return true;
  }

  void dispose() {
    for (final n in _nodes.values) {
      n.dispose();
    }
    _nodes.clear();
  }
}

/// A page of rows (Home, an album page...): Up / Down go row to row, to the
/// card each row was last on (Flutter's own direction search jumped across
/// rows of different shapes). Up past the first row: [onUpTop] (the tabs).
class MusicRows {
  final _rows = <String, MusicRowHandle>{};
  final _order = <String>[];

  MusicRowHandle row(String key) => _rows.putIfAbsent(key, () {
        return MusicRowHandle(key);
      });

  /// Called every build with the rows on screen, top to bottom.
  void order(List<String> keys) {
    _order
      ..clear()
      ..addAll(keys);
  }

  bool get hasFocus => _rows.values.any((r) => r.hasFocus);

  /// The first row with something to land on.
  MusicRowHandle? get first {
    for (final key in _order) {
      final row = _rows[key];
      if (row != null && row.canFocus) return row;
    }
    return null;
  }

  MusicRowHandle? get lastRow => _order.isEmpty ? null : _rows[_order.last];

  /// Up (-1) / Down (+1) from the focused row, past rows with nothing to
  /// land on (a line of text: Down stopped dead on it, TV emulator
  /// 2026-12-04); false at the ends.
  bool move(int step) {
    final at = _order.indexWhere((k) => _rows[k]?.hasFocus ?? false);
    if (at < 0) return false;
    for (var to = at + step; to >= 0 && to < _order.length; to += step) {
      final row = _rows[_order[to]];
      if (row != null && row.canFocus) {
        row.focus();
        return true;
      }
    }
    return false;
  }

  /// Left (-1) / Right (+1) inside the focused row ([MusicRowHandle.step]).
  bool side(int by) {
    for (final key in _order) {
      final row = _rows[key];
      if (row != null && row.hasFocus) return row.step(by);
    }
    return false;
  }

  void dispose() {
    for (final r in _rows.values) {
      r.dispose();
    }
    _rows.clear();
  }
}

/// What "focus the first row" means for the tab on screen (the shell asks
/// it on Down from the tabs).
class MusicFirstRow {
  bool Function()? _focus;

  void attach(bool Function() focus) => _focus = focus;

  void detach(bool Function() focus) {
    if (identical(_focus, focus)) _focus = null;
  }

  bool focus() => _focus?.call() ?? false;
}

/// The listen-only key handler of a [MusicRows] page (never a focus stop
/// itself: CLAUDE.md §10).
class MusicRowsKeys extends StatelessWidget {
  const MusicRowsKeys({
    super.key,
    required this.rows,
    required this.child,
    this.onUpTop,
    this.onDownEnd,
  });

  final MusicRows rows;
  final Widget child;
  final VoidCallback? onUpTop;
  final VoidCallback? onDownEnd;

  @override
  Widget build(BuildContext context) => Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, event) {
          if (event is KeyUpEvent) return KeyEventResult.ignored;
          final key = event.logicalKey;
          if (key == LogicalKeyboardKey.arrowUp) {
            if (rows.move(-1)) return KeyEventResult.handled;
            if (rows.hasFocus && onUpTop != null) {
              onUpTop!();
              return KeyEventResult.handled;
            }
          } else if (key == LogicalKeyboardKey.arrowDown) {
            if (rows.move(1)) return KeyEventResult.handled;
            if (rows.hasFocus && onDownEnd != null) {
              onDownEnd!();
              return KeyEventResult.handled;
            }
          } else if (key == LogicalKeyboardKey.arrowLeft ||
              key == LogicalKeyboardKey.arrowRight) {
            // A row's own grid (Songs) moves first; any other row goes card
            // by card and stops at its ends.
            if (rows.side(key == LogicalKeyboardKey.arrowRight ? 1 : -1)) {
              return KeyEventResult.handled;
            }
          }
          return KeyEventResult.ignored;
        },
        child: child,
      );
}

/// A shelf's title (and its small line above, Square's "STATION").
class MusicShelfTitle extends StatelessWidget {
  const MusicShelfTitle(this.title, {super.key, this.kicker, this.tv = false});

  final String title;
  final String? kicker;
  final bool tv;

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.fromLTRB(tv ? 28 : 20, 22, 20, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (kicker case final k?)
              Text(k.toUpperCase(), style: MusicStyle.kicker),
            Text(title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: MusicStyle.shelfTitle(context, tv: tv)),
          ],
        ),
      );
}

/// One song in a list: picture, title, artist, length; the one playing is
/// marked. Tap / OK [onTap]; hold: the song's menu.
class SongRow extends StatelessWidget {
  const SongRow({
    super.key,
    required this.song,
    required this.onTap,
    this.onHold,
    this.focusNode,
    this.number,
    this.width,
    this.trailing,
    this.onFocus,
  });

  /// A row's height: the 52 px picture, 6 px padding above and below, the
  /// 2.5 px focus ring (the Songs grid gave 64: its 4th row spilled 12 px
  /// into the shelf under it).
  static const extent = 69.0;

  final MusicTrack song;
  final VoidCallback onTap;
  final VoidCallback? onHold;
  final FocusNode? focusNode;

  /// An album's track number in place of the picture.
  final int? number;
  final double? width;
  final Widget? trailing;
  final VoidCallback? onFocus;

  @override
  Widget build(BuildContext context) {
    final player = MusicPlayer.instance;
    return ListenableBuilder(
      listenable: player,
      builder: (context, _) {
        final playing = player.current?.videoId == song.videoId;
        final accent = Theme.of(context).colorScheme.primary;
        final tv = context.read<AppPreferences?>()?.isTelevision ?? false;
        return SizedBox(
          width: width,
          child: MusicTile(
            focusNode: focusNode,
            onTap: onTap,
            onHold: onHold,
            onFocus: onFocus,
            radius: 10,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            builder: (context, focused) => Row(children: [
              if (number != null)
                SizedBox(
                  width: 36,
                  child: playing
                      ? Icon(Icons.graphic_eq, color: accent, size: 22)
                      : Text('$number',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                              color: MusicStyle.muted, fontSize: 15)),
                )
              else
                Stack(children: [
                  MusicArt(url: song.thumbnail, size: 52, radius: 6),
                  if (playing)
                    Positioned.fill(
                      child: Container(
                        decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(6)),
                        child: Icon(Icons.graphic_eq, color: accent),
                      ),
                    ),
                ]),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(song.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 16.5,
                            color: playing ? accent : Colors.white,
                            fontWeight: FontWeight.w500)),
                    if (song.artistLine.isNotEmpty)
                      Text(song.artistLine,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 14, color: MusicStyle.muted)),
                  ],
                ),
              ),
              if (trailing != null)
                trailing!
              else if (song.duration case final d?)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Text(musicClock(d),
                      style: const TextStyle(
                          color: MusicStyle.muted, fontSize: 13.5)),
                ),
              // Touch / mouse: the song's menu (Square's ⋯). A remote holds
              // OK instead (no extra stop on every row).
              if (onHold != null && !tv)
                ExcludeFocus(
                  child: IconButton(
                    tooltip: tr('More'),
                    icon: const Icon(Icons.more_horiz, color: Colors.white60),
                    onPressed: onHold,
                  ),
                ),
            ]),
          ),
        );
      },
    );
  }
}

/// "3:05", "1:02:03".
String musicClock(Duration d) {
  final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
}

/// A square card: an album, playlist, song or (round) artist.
class MusicCard extends StatelessWidget {
  const MusicCard({
    super.key,
    required this.title,
    required this.onTap,
    this.subtitle,
    this.image,
    this.size = 160,
    this.round = false,
    this.onHold,
    this.focusNode,
    this.onFocus,
    this.icon = Icons.album,
  });

  final String title;
  final String? subtitle;
  final String? image;
  final double size;
  final bool round;
  final VoidCallback onTap;
  final VoidCallback? onHold;
  final FocusNode? focusNode;
  final VoidCallback? onFocus;
  final IconData icon;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: size + 12,
        child: MusicTile(
          focusNode: focusNode,
          onTap: onTap,
          onHold: onHold,
          onFocus: onFocus,
          padding: const EdgeInsets.all(5),
          builder: (context, focused) => Column(
            crossAxisAlignment:
                round ? CrossAxisAlignment.center : CrossAxisAlignment.start,
            children: [
              MusicArt(
                  url: image,
                  size: size,
                  round: round,
                  radius: MusicStyle.corner,
                  icon: icon),
              const SizedBox(height: 8),
              Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: round ? TextAlign.center : TextAlign.start,
                  style: const TextStyle(
                      fontSize: 15.5,
                      color: Colors.white,
                      fontWeight: FontWeight.w500)),
              if (subtitle case final s? when s.isNotEmpty)
                Text(s,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: round ? TextAlign.center : TextAlign.start,
                    style: const TextStyle(
                        fontSize: 13.5, color: MusicStyle.muted)),
            ],
          ),
        ),
      );
}

/// A horizontal shelf of [MusicCard]s (one [MusicRows] row).
class MusicCardShelf extends StatefulWidget {
  const MusicCardShelf({
    super.key,
    required this.handle,
    required this.title,
    required this.count,
    required this.card,
    this.kicker,
    this.cardSize = 160,
    this.tv = false,
  });

  final MusicRowHandle handle;
  final String title;
  final String? kicker;
  final int count;
  final double cardSize;
  final bool tv;

  /// The card at i (its focus node and size given).
  final Widget Function(BuildContext context, int i, FocusNode node,
      double size, VoidCallback onFocus) card;

  @override
  State<MusicCardShelf> createState() => _MusicCardShelfState();
}

class _MusicCardShelfState extends State<MusicCardShelf> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final handle = widget.handle
      ..scroll = _scroll
      ..extent = widget.cardSize + 12 + 8
      ..count = widget.count;
    final list = ListView.builder(
      controller: _scroll,
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.symmetric(horizontal: widget.tv ? 22 : 14),
      itemExtent: widget.cardSize + 12 + 8,
      itemCount: widget.count,
      itemBuilder: (context, i) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: widget.card(
            context, i, handle.node(i), widget.cardSize, () => handle.last = i),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        MusicShelfTitle(widget.title, kicker: widget.kicker, tv: widget.tv),
        SizedBox(
          height: widget.cardSize + 70,
          child: isDesktop
              ? DesktopRowScroller(
                  controller: _scroll, arrowTop: 0, child: list)
              : list,
        ),
      ],
    );
  }
}

/// Square's "Song mixes": songs in columns of four rows, the columns side
/// by side (one [MusicRows] row; Up / Down inside a column first).
class SongGridShelf extends StatefulWidget {
  const SongGridShelf({
    super.key,
    required this.handle,
    required this.title,
    required this.songs,
    required this.onPlay,
    required this.onHold,
    this.kicker,
    this.tv = false,
    this.rows = 4,
  });

  final MusicRowHandle handle;
  final String title;
  final String? kicker;
  final List<MusicTrack> songs;
  final void Function(int index) onPlay;
  final void Function(MusicTrack song) onHold;
  final bool tv;
  final int rows;

  @override
  State<SongGridShelf> createState() => _SongGridShelfState();
}

class _SongGridShelfState extends State<SongGridShelf> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final at = widget.handle.last;
    final key = event.logicalKey;
    int? to;
    if (key == LogicalKeyboardKey.arrowUp && at % widget.rows > 0) to = at - 1;
    if (key == LogicalKeyboardKey.arrowDown &&
        at % widget.rows < widget.rows - 1 &&
        at + 1 < widget.songs.length) {
      to = at + 1;
    }
    if (key == LogicalKeyboardKey.arrowLeft && at - widget.rows >= 0) {
      to = at - widget.rows;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      final next = at + widget.rows;
      if (next < widget.songs.length) {
        to = next;
      } else if ((at ~/ widget.rows + 1) * widget.rows < widget.songs.length) {
        to = widget.songs.length - 1; // the last, shorter column
      }
    }
    if (to == null) {
      // Left / Right past the ends stay; Up / Down leave the shelf.
      return key == LogicalKeyboardKey.arrowLeft ||
              key == LogicalKeyboardKey.arrowRight
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    widget.handle.last = to;
    widget.handle.focus();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final columnWidth =
        widget.tv ? 440.0 : math.min(420.0, math.max(260.0, width * 0.82));
    final columns = (widget.songs.length / widget.rows).ceil();
    final handle = widget.handle
      ..scroll = _scroll
      ..extent = columnWidth / widget.rows
      ..count = widget.songs.length;
    final list = ListView.builder(
      controller: _scroll,
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.symmetric(horizontal: widget.tv ? 22 : 10),
      itemExtent: columnWidth,
      itemCount: columns,
      itemBuilder: (context, c) => Column(
        children: [
          for (var r = 0; r < widget.rows; r++)
            if (c * widget.rows + r < widget.songs.length)
              SongRow(
                song: widget.songs[c * widget.rows + r],
                focusNode: handle.node(c * widget.rows + r),
                onFocus: () => handle.last = c * widget.rows + r,
                onTap: () => widget.onPlay(c * widget.rows + r),
                onHold: () => widget.onHold(widget.songs[c * widget.rows + r]),
              ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        MusicShelfTitle(widget.title, kicker: widget.kicker, tv: widget.tv),
        Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: _onKey,
          child: SizedBox(
            height: widget.rows * SongRow.extent + 8,
            child: isDesktop
                ? DesktopRowScroller(controller: _scroll, child: list)
                : list,
          ),
        ),
      ],
    );
  }
}

/// Mood / genre chips along the top of Home (Relax, Workout...).
class MusicChips extends StatelessWidget {
  const MusicChips({
    super.key,
    required this.handle,
    required this.labels,
    required this.onTap,
    this.tv = false,
    this.selected,
  });

  final MusicRowHandle handle;
  final List<String> labels;
  final void Function(int i) onTap;
  final bool tv;

  /// The chip that is on (Library's filters), lit like Square's.
  final int? selected;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 58,
        child: ListView.builder(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.fromLTRB(tv ? 24 : 14, 8, 14, 4),
          itemCount: (handle..count = labels.length).count,
          itemBuilder: (context, i) => Padding(
            padding: const EdgeInsets.only(right: 8),
            child: MusicTile(
              focusNode: handle.node(i),
              onFocus: () => handle.last = i,
              onTap: () => onTap(i),
              radius: 24,
              builder: (context, focused) => Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
                decoration: BoxDecoration(
                  color: selected == i
                      ? Colors.white.withValues(alpha: 0.85)
                      : Colors.white.withValues(alpha: 0.09),
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: Colors.white12),
                ),
                child: Text(labels[i],
                    style: TextStyle(
                        fontSize: 16,
                        color: selected == i ? Colors.black : Colors.white)),
              ),
            ),
          ),
        ),
      );
}

/// A message in an empty page (nothing played yet, no connection...).
class MusicEmpty extends StatelessWidget {
  const MusicEmpty(
      {super.key,
      required this.icon,
      required this.text,
      this.action,
      this.onAction,
      this.focusNode});

  final IconData icon;
  final String text;
  final String? action;
  final VoidCallback? onAction;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: Colors.white30),
            const SizedBox(height: 14),
            Text(text,
                textAlign: TextAlign.center,
                style: const TextStyle(color: MusicStyle.muted, fontSize: 16)),
            if (action != null && onAction != null) ...[
              const SizedBox(height: 16),
              FilledButton.tonal(
                  focusNode: focusNode,
                  onPressed: onAction,
                  child: Text(action!)),
            ],
          ],
        ),
      );
}

/// "YouTube Music didn't answer" with Retry. Apple's V-Musik asks a
/// V-Musik server (a box at home): never YouTube's name there, and a box
/// that signed this device out (its New password) says so.
String musicUnavailableText() {
  if (kAppStoreBinary || MusicPlayer.serverOnly) {
    if (ServerMusicCatalog.active?.signedOut ?? false) {
      return tr(
          'The V-Musik server signed this device out. Add it again in Media Hub with its new password.');
    }
    return tr(
        "The V-Musik server didn't answer. Check that it's on and reachable, then try again.");
  }
  return tr("YouTube Music didn't answer. Check the connection and try again.");
}
