// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../l10n/l10n.dart';
import '../../../models/cyberpunk_palette.dart';
import '../../../services/app_preferences.dart';
import '../../../utils/constants.dart';
import '../../../utils/desktop_platform.dart';
import '../../../widgets/ink_layer.dart';
import '../walkthrough_card.dart';
import '../walkthrough_step.dart';

/// A TV box or a computer (the TV layout: tabs column or pill, interface
/// size). A phone held upright has its own bottom tab bar.
bool _tvLayout(BuildContext context) {
  final prefs = context.read<AppPreferences?>();
  if (prefs == null) return false;
  if (prefs.isTelevision || isDesktopTarget) return true;
  final size = MediaQuery.sizeOf(context);
  return size.width > size.height;
}

/// Main tabs as pictures: Left column / Top pill / Top pill that slides
/// away (Settings > Appearance > Look > Main tabs, the same setter).
class LookTabsStep extends WalkthroughStep {
  const LookTabsStep();

  @override
  String get id => 'look_tabs';

  @override
  String get section => 'look';

  @override
  bool available(BuildContext context, WalkthroughAnswers answers) =>
      _tvLayout(context);

  @override
  Widget build(BuildContext context, WalkthroughHost host) {
    final prefs = context.watch<AppPreferences>();
    final options = [
      ('column', tr('Left column'), _TabsLayout.column),
      ('pill', tr('Top pill'), _TabsLayout.pill),
      ('pill_auto', tr('Top pill, slides away'), _TabsLayout.pillSlides),
    ];
    return WalkthroughCard(
      title: tr('Where do you want the tabs?'),
      body: tr(
          'Live TV, Movies, TV Shows and the other tabs: in a column on the left, or in a pill along the top. The pill can also slide away while you browse (Up brings it back).'),
      actions: _lookActions(host),
      child: _PictureRow(children: [
        for (final (value, label, layout) in options)
          PictureChoice(
            key: ValueKey('walkthrough-tabs-$value'),
            label: label,
            selected: prefs.mainTabs == value,
            onTap: () => prefs.setMainTabs(value),
            picture: _TabsPicture(layout: layout),
          ),
      ]),
    );
  }
}

/// Interface size with a guide row drawn at each size (Settings >
/// Appearance > Look > Interface size).
class LookSizeStep extends WalkthroughStep {
  const LookSizeStep();

  @override
  String get id => 'look_size';

  @override
  String get section => 'look';

  @override
  bool available(BuildContext context, WalkthroughAnswers answers) =>
      _tvLayout(context);

  @override
  Widget build(BuildContext context, WalkthroughHost host) {
    final prefs = context.watch<AppPreferences>();
    final options = [
      ('compact', tr('Compact'), 0.72),
      ('normal', tr('Normal'), 1.0),
      ('large', tr('Large'), 1.3),
    ];
    return WalkthroughCard(
      title: tr('How big should things be?'),
      body: tr(
          'Compact fits more on screen. Large has bigger text and rows, easier to read from the couch.'),
      actions: _lookActions(host),
      child: _PictureRow(children: [
        for (final (value, label, scale) in options)
          PictureChoice(
            key: ValueKey('walkthrough-size-$value'),
            label: label,
            selected: prefs.uiSize == value,
            onTap: () => prefs.setUiSize(value),
            picture: _GuideRowPicture(scale: scale),
          ),
      ]),
    );
  }
}

/// The theme colour: Settings' palettes as swatches, applied at once (the
/// walkthrough itself takes the colour).
class LookColourStep extends WalkthroughStep {
  const LookColourStep();

  @override
  String get id => 'look_colour';

  @override
  String get section => 'look';

  @override
  bool available(BuildContext context, WalkthroughAnswers answers) =>
      context.read<AppPreferences?>() != null;

  @override
  Widget build(BuildContext context, WalkthroughHost host) {
    final prefs = context.watch<AppPreferences>();
    return WalkthroughCard(
      title: tr('Pick a colour'),
      body: tr(
          'The colour of the focus outline, the selected tab and badges. Each profile has its own.'),
      actions: _lookActions(host),
      child: Wrap(
        alignment: WrapAlignment.center,
        spacing: 10,
        runSpacing: 10,
        children: [
          for (final p in AppConstants.cyberpunkPalettes)
            _Swatch(
              key: ValueKey('walkthrough-colour-${p.id}'),
              palette: p,
              selected: prefs.palette.id == p.id,
              onTap: () => prefs.setPalette(p),
            ),
        ],
      ),
    );
  }
}

List<WalkthroughAction> _lookActions(WalkthroughHost host) => [
      WalkthroughAction(tr('Next'), host.next, primary: true),
      WalkthroughAction(tr('Skip this part'), host.skipSection),
      WalkthroughAction(tr('Back'), host.back),
    ];

/// Three pictures side by side; stacked on a narrow screen.
class _PictureRow extends StatelessWidget {
  const _PictureRow({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, c) {
          final width = c.maxWidth < 420 ? c.maxWidth : 190.0;
          return Wrap(
            alignment: WrapAlignment.center,
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final child in children) SizedBox(width: width, child: child)
            ],
          );
        },
      );
}

/// One picture to pick: gold outline on the one in use, a glow where the
/// remote is.
class PictureChoice extends StatefulWidget {
  const PictureChoice({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    required this.picture,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Widget picture;

  @override
  State<PictureChoice> createState() => _PictureChoiceState();
}

class _PictureChoiceState extends State<PictureChoice> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final border = widget.selected
        ? scheme.primary
        : (_focused ? Colors.white : Colors.white24);
    return InkLayer(
      child: InkWell(
        autofocus: widget.selected,
        borderRadius: BorderRadius.circular(14),
        onTap: widget.onTap,
        onFocusChange: (f) => setState(() => _focused = f),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            color: _focused ? Colors.white10 : Colors.transparent,
            border: Border.all(
                color: border, width: widget.selected || _focused ? 2 : 1),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AspectRatio(aspectRatio: 16 / 9, child: widget.picture),
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (widget.selected) ...[
                    Icon(Icons.check, size: 16, color: scheme.primary),
                    const SizedBox(width: 4),
                  ],
                  Flexible(
                    child: Text(widget.label,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color:
                                widget.selected ? scheme.primary : Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w600)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

enum _TabsLayout { column, pill, pillSlides }

/// A small TV screen drawn with boxes in the theme's colours: the tabs, the
/// groups and the guide. Built, not a screenshot (never out of date).
class _TabsPicture extends StatelessWidget {
  const _TabsPicture({required this.layout});
  final _TabsLayout layout;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    Widget bar(double w, {Color? color, double h = 3}) => Container(
          width: w,
          height: h,
          margin: const EdgeInsets.symmetric(vertical: 2),
          decoration: BoxDecoration(
              color: color ?? Colors.white30,
              borderRadius: BorderRadius.circular(2)),
        );
    final groups = Container(
      width: 28,
      padding: const EdgeInsets.all(4),
      decoration: const BoxDecoration(
          border: Border(right: BorderSide(color: Colors.white12))),
      child: Column(children: [
        bar(18, color: accent),
        for (var i = 0; i < 5; i++) bar(18),
      ]),
    );
    final guide = Expanded(
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Column(children: [
          for (var i = 0; i < 6; i++)
            Row(children: [
              bar(10, color: Colors.white54),
              const SizedBox(width: 3),
              Expanded(
                  child: bar(double.infinity, color: Colors.white12, h: 5)),
            ]),
        ]),
      ),
    );
    final pill = Container(
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.white10,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
            color: layout == _TabsLayout.pillSlides
                ? accent.withValues(alpha: 0.45)
                : accent),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        bar(10, color: accent),
        for (var i = 0; i < 4; i++) ...[const SizedBox(width: 4), bar(8)],
      ]),
    );
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF0B0B0B),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.white24),
      ),
      clipBehavior: Clip.antiAlias,
      child: switch (layout) {
        _TabsLayout.column => Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                width: 22,
                color: Colors.white.withValues(alpha: 0.06),
                padding: const EdgeInsets.all(4),
                child: Column(children: [
                  bar(14, color: accent),
                  for (var i = 0; i < 4; i++) bar(14),
                ]),
              ),
              groups,
              guide,
            ],
          ),
        _ => Column(
            children: [
              Opacity(
                opacity: layout == _TabsLayout.pillSlides ? 0.55 : 1,
                child: pill,
              ),
              if (layout == _TabsLayout.pillSlides)
                Icon(Icons.keyboard_arrow_up, size: 10, color: accent),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [groups, guide],
                ),
              ),
            ],
          ),
      },
    );
  }
}

/// One guide row (logo, channel, programme) at an interface size.
class _GuideRowPicture extends StatelessWidget {
  const _GuideRowPicture({required this.scale});
  final double scale;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final rowHeight = 22 * scale;
    final font = 7.5 * scale;
    Widget row(bool focused) => Container(
          height: rowHeight,
          margin: const EdgeInsets.symmetric(vertical: 1.5),
          decoration: BoxDecoration(
            color: focused ? Colors.white10 : Colors.transparent,
            border: Border.all(
                color: focused ? accent : Colors.white12,
                width: focused ? 1.2 : 0.6),
            borderRadius: BorderRadius.circular(3),
          ),
          child: Row(children: [
            Container(
              width: rowHeight * 1.4,
              margin: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2)),
            ),
            Expanded(
              child: Text('21:00  ${tr('News')}',
                  maxLines: 1,
                  overflow: TextOverflow.clip,
                  softWrap: false,
                  style: TextStyle(color: Colors.white, fontSize: font)),
            ),
          ]),
        );
    return Container(
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: const Color(0xFF0B0B0B),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.white24),
      ),
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(
        physics: const NeverScrollableScrollPhysics(),
        child:
            Column(children: [row(true), row(false), row(false), row(false)]),
      ),
    );
  }
}

class _Swatch extends StatefulWidget {
  const _Swatch(
      {super.key,
      required this.palette,
      required this.selected,
      required this.onTap});
  final CyberpunkPalette palette;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_Swatch> createState() => _SwatchState();
}

class _SwatchState extends State<_Swatch> with SingleTickerProviderStateMixin {
  bool _focused = false;

  /// A colour just picked blooms: the circle swells and a ring spreads from
  /// it, once (not for the colour already chosen when the page opens).
  late final AnimationController _bloom = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 520));

  @override
  void didUpdateWidget(_Swatch old) {
    super.didUpdateWidget(old);
    if (widget.selected &&
        !old.selected &&
        !MediaQuery.disableAnimationsOf(context)) {
      _bloom.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _bloom.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    // Platinum (isMinimal) keeps the brand gold in primary / secondary for
    // the wordmark only; its focus outline, tab and badges are white
    // (tv_theme.dart), so its swatch is silver (owner, 2026-12-11: "the
    // platinum palette shows gold but it's actually silver").
    final colors = p.isMinimal
        ? const [Color(0xFFF4F5F7), Color(0xFF9AA0A8)]
        : [p.primary, p.secondary];
    final ring = p.isMinimal ? Colors.white : p.primary;
    return Tooltip(
      message: tr(p.label),
      child: InkLayer(
        child: InkWell(
          autofocus: widget.selected,
          customBorder: const CircleBorder(),
          onTap: widget.onTap,
          onFocusChange: (f) => setState(() => _focused = f),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedBuilder(
                animation: _bloom,
                builder: (context, child) {
                  final v = _bloom.value;
                  final pulse = math.sin(math.pi * v);
                  return CustomPaint(
                    foregroundPainter: v <= 0 || v >= 1
                        ? null
                        : _RingPainter(
                            progress: Curves.easeOutCubic.transform(v),
                            color: ring),
                    child: Transform.scale(
                        scale: 1 + 0.2 * pulse, child: child),
                  );
                },
                child: Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                        colors: colors,
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight),
                    border: Border.all(
                        color: _focused
                            ? Colors.white
                            : (widget.selected ? ring : Colors.white24),
                        width: _focused || widget.selected ? 3 : 1),
                  ),
                  child: widget.selected
                      ? const Icon(Icons.check,
                          color: Colors.black87, size: 22)
                      : null,
                ),
              ),
              const SizedBox(height: 4),
              SizedBox(
                width: 76,
                child: Text(tr(p.label),
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 11,
                        color:
                            widget.selected ? Colors.white : Colors.white60)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The ring spreading from a colour just picked.
class _RingPainter extends CustomPainter {
  const _RingPainter({required this.progress, required this.color});
  final double progress;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawCircle(
      size.center(Offset.zero),
      size.shortestSide / 2 + 26 * progress,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5 * (1 - progress) + 0.5
        ..color = color.withValues(alpha: 0.75 * (1 - progress)),
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.progress != progress || old.color != color;
}
