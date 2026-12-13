// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../models/channel.dart';
import '../utils/refined_finish.dart';

/// The player's side drawers' one look (owner, 2026-12-12: "use the same
/// kind of menu texture as our left drawer. Especially on phone"): the
/// left panel (`PlayerSidePanel`) and the live Stream sources drawer
/// (`showLiveSourceDrawer`) share these pieces.
class PlayerPanel {
  PlayerPanel._();

  /// The widest a drawer gets (a TV, a computer).
  static const width = 400.0;

  /// A drawer's width on this screen: [width], at most 88 % of a phone's.
  static double widthOn(BuildContext context) =>
      math.min(width, MediaQuery.sizeOf(context).width * 0.88);

  /// See-through over the video, no live blur (a moving picture under a
  /// blur costs every frame on the Homatics: CLAUDE.md §10 (11)).
  static Color surface(BuildContext context) =>
      RefinedFinish.surface(context, Colors.black.withValues(alpha: 0.62));

  static const rowHeight = 64.0;
}

/// The tabs along a drawer's top: text with a gold underline under the one
/// on screen; a long label shrinks instead of being cut.
class PlayerPanelTabs extends StatelessWidget {
  const PlayerPanelTabs(
      {super.key,
      required this.labels,
      required this.selected,
      required this.onTap});

  final List<String> labels;
  final int selected;
  final void Function(int i) onTap;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 16, 12, 8),
      child: Row(
        children: [
          for (var i = 0; i < labels.length; i++)
            Expanded(
              child: InkWell(
                canRequestFocus: false,
                onTap: () => onTap(i),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        color: i == selected ? accent : Colors.white24,
                        width: i == selected ? 3 : 1,
                      ),
                    ),
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      labels[i],
                      maxLines: 1,
                      style: TextStyle(
                        color: i == selected ? accent : Colors.white70,
                        fontSize: 14,
                        fontWeight:
                            i == selected ? FontWeight.bold : FontWeight.normal,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// One row's box: plain, the gold box while it is the one picked.
class PlayerPanelRow extends StatelessWidget {
  const PlayerPanelRow({
    super.key,
    required this.selected,
    required this.child,
    this.onTap,
    this.onLongPress,
  });

  final bool selected;
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: InkWell(
        canRequestFocus: false,
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: selected
                ? Color.lerp(Colors.black, accent, 0.25)
                : Colors.transparent,
            border: Border.all(
                color: selected ? accent : Colors.transparent, width: 2),
            borderRadius: BorderRadius.circular(8),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// WATCHING (the left panel), CURRENT STREAM (Sources): a small outlined tag.
class PlayerPanelTag extends StatelessWidget {
  const PlayerPanelTag(this.label, {super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        border: Border.all(color: accent),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(label.toUpperCase(),
          style: TextStyle(
              color: accent, fontSize: 10, fontWeight: FontWeight.w800)),
    );
  }
}

/// A channel's logo, decoded small (CLAUDE.md §10 (6)).
class PlayerPanelLogo extends StatelessWidget {
  const PlayerPanelLogo(this.channel, {super.key});

  final Channel channel;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 36,
        height: 36,
        child: (channel.logoUrl != null && channel.logoUrl!.isNotEmpty)
            ? CachedNetworkImage(
                imageUrl: channel.logoUrl!,
                fit: BoxFit.contain,
                memCacheWidth: 160,
                errorWidget: (_, __, ___) =>
                    const Icon(Icons.tv, color: Colors.white54))
            : const Icon(Icons.tv, color: Colors.white54),
      );
}

/// A row's two lines: the name, then the detail. [topSpans]: styled pieces
/// of the first line (a game's coloured scores) in place of plain [top].
class PlayerPanelLines extends StatelessWidget {
  const PlayerPanelLines(this.top, this.bottom, {super.key, this.topSpans});

  final String top;
  final String bottom;
  final List<InlineSpan>? topSpans;

  @override
  Widget build(BuildContext context) => Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text.rich(
              TextSpan(text: topSpans == null ? top : null, children: topSpans),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w600)),
          if (bottom.isNotEmpty)
            Text(bottom,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white60, fontSize: 12)),
        ],
      );
}

/// The keys line at a drawer's bottom.
class PlayerPanelHint extends StatelessWidget {
  const PlayerPanelHint(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
        child: Text(text,
            style: const TextStyle(color: Colors.white54, fontSize: 11)),
      );
}
