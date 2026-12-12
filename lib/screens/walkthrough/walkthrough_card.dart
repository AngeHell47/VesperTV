// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../widgets/mode_button.dart';
import 'walkthrough_coach.dart';
import 'walkthrough_motion.dart';
import 'walkthrough_step.dart';

/// Where the walkthrough is, for the small line at the top of every page
/// ("Playlist · 2 of 8"). Put in by the host ([WalkthroughScreen]); a card
/// without it (a step's own test) simply has no line.
class WalkthroughProgress extends InheritedWidget {
  const WalkthroughProgress({
    super.key,
    required this.section,
    required this.position,
    required this.count,
    double? from,
    required super.child,
  }) : from = from ?? (count == 0 ? 0 : position / count);

  /// The section's name, already translated.
  final String section;

  /// 1-based place of this page among the pages left in this run.
  final int position;
  final int count;

  /// Where the bar was on the page before (0..1): it fills from there.
  final double from;

  static WalkthroughProgress? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<WalkthroughProgress>();

  @override
  bool updateShouldNotify(WalkthroughProgress old) =>
      old.section != section || old.position != position || old.count != count;
}

/// The look of an explainer / question page of the first-setup walkthrough:
/// a dark glass panel in the middle with a gold edge, a title, a few lines,
/// optional [child] (a choice list, a picker), then the [actions] as
/// buttons. The first button has the remote's focus (the primary one when
/// there is one). Readable at 960x540 (a TV box) and 360x640 (a phone): the
/// panel scrolls when it doesn't fit, buttons stack on a narrow screen.
///
/// It arrives with a little motion (walkthrough_motion.dart): the panel
/// slides in from the side the page came from, its lines rise one after the
/// other, a light runs once along the gold edge. [hero] adds a glow and
/// sparkles round the picture (the first page), [celebrate] a burst of stars
/// (the last one). Reduce motion = a quick fade only.
class WalkthroughCard extends StatefulWidget {
  const WalkthroughCard({
    super.key,
    required this.title,
    required this.body,
    this.picture,
    this.child,
    required this.actions,
    this.hero = false,
    this.celebrate = false,
  });

  final String title;
  final String body;

  /// Above the title (an icon, a logo). Kept small.
  final Widget? picture;

  /// Between the body and the buttons.
  final Widget? child;
  final List<WalkthroughAction> actions;

  /// The picture gets a glow, a ring and sparkles as the page arrives.
  final bool hero;

  /// A one-shot burst of gold stars over the page.
  final bool celebrate;

  @override
  State<WalkthroughCard> createState() => _WalkthroughCardState();
}

class _WalkthroughCardState extends State<WalkthroughCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _enter;
  late final int _dir;
  late final bool _big;
  bool _reduce = false;
  bool _started = false;

  int get _totalMs => widget.celebrate
      ? 2300
      : widget.hero
          ? 1500
          : 1150;

  @override
  void initState() {
    super.initState();
    final motion = WalkthroughMotion.maybeOf(context);
    _dir = motion?.direction ?? 0;
    _big = motion?.big ?? false;
    _enter = AnimationController(
        vsync: this, duration: Duration(milliseconds: _totalMs));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _reduce = MediaQuery.disableAnimationsOf(context);
    if (_reduce) _enter.duration = const Duration(milliseconds: 180);
    _enter.forward();
  }

  @override
  void dispose() {
    _enter.dispose();
    super.dispose();
  }

  /// A part of the arrival: from [startMs], for [durMs].
  Animation<double> _part(int startMs, int durMs,
      [Curve curve = Curves.easeOutCubic]) {
    if (_reduce) return _enter.drive(CurveTween(curve: Curves.easeOut));
    return _enter.drive(CurveTween(
        curve: Interval(math.min(1.0, startMs / _totalMs),
            math.min(1.0, (startMs + durMs) / _totalMs),
            curve: curve)));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final progress = WalkthroughProgress.maybeOf(context);
    final actions = widget.actions;
    final focusIndex = actions.indexWhere((a) => a.primary);
    final first = focusIndex < 0 ? 0 : focusIndex;
    final glint = walkthroughGlint(context);
    final rise = _reduce ? 0.0 : 14.0;
    // The panel: slides in from the side the page came from.
    final pageMs = _big ? 520 : 420;
    final pageIn = _part(0, pageMs);
    final slide = _reduce ? 0.0 : (_big ? 72.0 : 40.0) * _dir;
    final from = _reduce ? 1.0 : (_big ? 0.94 : 0.96);
    // A Scaffold: a snackbar from a screen the walkthrough opened (Add
    // Playlist's "Playlist added.") shows here when it comes back. Over the
    // host's sky (progress != null) it is see-through.
    return Scaffold(
      backgroundColor: progress != null ? Colors.transparent : Colors.black,
      body: Stack(
        children: [
          SafeArea(
            child: Padding(
              // Apple TV: clear of the TV's edges (TvCanvas reports no padding).
              padding: EdgeInsets.symmetric(vertical: walkthroughSafeMargin),
              child: LayoutBuilder(builder: (context, constraints) {
                final narrow = constraints.maxWidth < 600 ||
                    MediaQuery.textScalerOf(context).scale(16) > 20;
                final short = constraints.maxHeight < 600;
                var lineAt = 90;
                int next() => lineAt += 60;
                Widget reveal(Widget w, [int? at]) => WalkthroughReveal(
                    animation: _part(at ?? next(), 420),
                    rise: rise,
                    child: w);
                final buttons = [
                  for (var i = 0; i < actions.length; i++)
                    WalkthroughFocusGlow(
                      child: ModeButton(
                        key: ValueKey('walkthrough-action-$i'),
                        label: actions[i].label,
                        selected: false,
                        autofocus: i == first,
                        onTap: actions[i].onTap,
                      ),
                    ),
                ];
                Widget? picture = widget.picture == null
                    ? null
                    : SizedBox(
                        height: short ? 56 : 72, child: widget.picture);
                if (picture != null && widget.hero && !_reduce) {
                  // Its own layer: the glow's frames don't redraw the panel.
                  picture = RepaintBoundary(
                      child: CustomPaint(
                    painter: WalkthroughHeroPainter(
                      progress: _enter.drive(CurveTween(
                          curve: Interval(0, 1300 / _totalMs))),
                      color: glint,
                    ),
                    child: ScaleTransition(
                      scale: _part(80, 700, Curves.easeOutBack),
                      child: picture,
                    ),
                  ));
                }
                final lines = <Widget>[
                  if (picture != null) ...[
                    reveal(Center(child: picture), 90),
                    SizedBox(height: short ? 10 : 16),
                  ],
                  reveal(
                    Semantics(
                      header: true,
                      child: Text(
                        widget.title,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: short ? 21 : 24,
                            fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                  if (widget.body.isNotEmpty) ...[
                    SizedBox(height: short ? 8 : 12),
                    reveal(Text(
                      widget.body,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          color: Colors.white70, fontSize: 15, height: 1.35),
                    )),
                  ],
                  if (widget.child != null) ...[
                    SizedBox(height: short ? 12 : 18),
                    reveal(widget.child!),
                  ],
                  if (buttons.isNotEmpty) ...[
                    SizedBox(height: short ? 16 : 24),
                    if (narrow)
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var i = 0; i < buttons.length; i++) ...[
                            if (i > 0) const SizedBox(height: 10),
                            reveal(buttons[i]),
                          ],
                        ],
                      )
                    else
                      // Same height for every button when a label wraps (a
                      // longer translation).
                      IntrinsicHeight(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (var i = 0; i < buttons.length; i++) ...[
                              if (i > 0) const SizedBox(width: 12),
                              Expanded(child: reveal(buttons[i])),
                            ],
                          ],
                        ),
                      ),
                  ],
                ];
                // Its own layer (review, 2026-12-11): the slide and scale only
                // move it, the edge light and the fill fading in draw around
                // it, and the lines' fades change their layers' opacity, so
                // none of them records the panel's text again each frame.
                final panel = RepaintBoundary(
                    child: Padding(
                  padding: EdgeInsets.fromLTRB(narrow ? 18 : 30,
                      short ? 18 : 26, narrow ? 18 : 30, short ? 18 : 24),
                  child: FocusTraversalGroup(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: lines,
                    ),
                  ),
                ));
                return Column(
                  children: [
                    if (progress != null)
                      Padding(
                        padding:
                            EdgeInsets.fromLTRB(16, short ? 10 : 18, 16, 0),
                        child: WalkthroughReveal(
                          animation: _part(0, 380),
                          rise: 0,
                          child: _ProgressLine(progress: progress),
                        ),
                      ),
                    Expanded(
                      child: SingleChildScrollView(
                        padding: EdgeInsets.symmetric(
                            horizontal: narrow ? 14 : 32,
                            vertical: short ? 10 : 24),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                              minHeight: constraints.maxHeight -
                                  (progress != null ? 60 : 0) -
                                  (short ? 20 : 48)),
                          child: Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 720),
                              child: AnimatedBuilder(
                                animation: pageIn,
                                child: panel,
                                builder: (context, panel) {
                                  final v = pageIn.value;
                                  final border = scheme.primary
                                      .withValues(alpha: 0.55 * v);
                                  return Transform.translate(
                                    offset: Offset(slide * (1 - v), 0),
                                    child: Transform.scale(
                                      scale: from + (1 - from) * v,
                                      child: CustomPaint(
                                        foregroundPainter: _reduce
                                            ? null
                                            : WalkthroughEdgeSweep(
                                                progress: _part(150, 900,
                                                    Curves.easeInOut),
                                                color: glint,
                                                radius: 22,
                                                reverse: _dir < 0,
                                              ),
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            color: Color.fromARGB(
                                                (0xF0 * v).round(),
                                                0x12,
                                                0x12,
                                                0x12),
                                            borderRadius:
                                                BorderRadius.circular(22),
                                            border: Border.all(color: border),
                                          ),
                                          child: panel,
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              }),
            ),
          ),
          if (widget.celebrate && !_reduce)
            Positioned.fill(
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: WalkthroughBurstPainter(
                      seconds: _enter.drive(Tween<double>(
                          begin: -0.35, end: _totalMs / 1000 - 0.35)),
                      color: glint,
                      origin: const Alignment(0, -0.35),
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

class _ProgressLine extends StatelessWidget {
  const _ProgressLine({required this.progress});
  final WalkthroughProgress progress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ExcludeFocus(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Flexible(
            child: Text(
              '${progress.section} · ${progress.position} / ${progress.count}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  color: scheme.primary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.4),
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 96,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(2),
              // Fills from where the page before left it.
              child: TweenAnimationBuilder<double>(
                tween: Tween(
                    begin: progress.from,
                    end: progress.count == 0
                        ? 0
                        : progress.position / progress.count),
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 520),
                curve: Curves.easeOutCubic,
                builder: (context, value, _) => LinearProgressIndicator(
                  value: value,
                  minHeight: 3,
                  backgroundColor: Colors.white12,
                  color: scheme.primary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
