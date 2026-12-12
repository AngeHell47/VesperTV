// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../l10n/l10n.dart';
import '../../../services/app_preferences.dart';
import '../../../services/music/music_player.dart';
import '../../../utils/app_store.dart';
import '../../../utils/constants.dart';
import '../../../widgets/ink_layer.dart';
import '../walkthrough_card.dart';
import '../walkthrough_step.dart';

/// `mode`: Basic or Advanced, right after Welcome (owner, 2026-12-12: "add
/// the Minimalist option during the setup walkthrough. Explain what it does
/// and sell it as Your typical basic IPTV player and the Advance option
/// which is the full potential of the app as the Universal Media player").
///
/// Basic = Settings > Appearance > Look > Minimalist on (`setMinimalist`,
/// the same setter): the later pages about what it hides (profiles, Home,
/// Sports Trak, Media Hub, V-Musik) leave themselves out. Advanced = off
/// (nothing to do when it already is). OK on a card picks it and goes on.
class ModeStep extends WalkthroughStep {
  const ModeStep();

  @override
  String get id => 'mode';

  @override
  String get section => 'start';

  @override
  bool available(BuildContext context, WalkthroughAnswers answers) =>
      context.read<AppPreferences?>() != null && !AppPreferences.musicOnly;

  /// Tests: act as a device with V-Musik (or without); null = real.
  @visibleForTesting
  static bool? debugMusic;

  /// V-Musik is named only where it exists (never on Apple).
  static bool get music =>
      !kAppStoreBinary && (debugMusic ?? MusicPlayer.supported);

  /// What Basic is (Minimalist's own help, Settings > Appearance > Look).
  static List<String> basicLines() => [
        tr('Live TV with the classic compact guide'),
        tr('Groups that fold away'),
        tr('Movies and TV Shows from your playlist'),
        tr('A plain look, without Refined finish'),
        music
            ? tr('No Home, profiles, {sports}, Media Hub or V-Musik',
                {'sports': AppConstants.sportsTabName})
            : tr('No Home, profiles, {sports} or Media Hub',
                {'sports': AppConstants.sportsTabName}),
      ];

  /// What Advanced adds on top of the playlists.
  static List<String> advancedLines() => [
        tr('Home with your own rows and profiles'),
        tr('{sports}: live scores and the channel for each game',
            {'sports': AppConstants.sportsTabName}),
        tr('The Media Hub: your own media servers and sources'),
        tr('Multiview: several channels at once'),
        if (music) tr('V-Musik: your music, in its own tab'),
      ];

  /// Where to switch later, in the app's own words.
  static String switchLine() => tr('You can switch any time in {place}.', {
        'place': [
          tr('Settings'),
          tr('Appearance'),
          tr('Look'),
          tr('Minimalist')
        ].join(' > '),
      });

  @override
  Widget build(BuildContext context, WalkthroughHost host) =>
      _ModePage(host: host);
}

class _ModePage extends StatefulWidget {
  const _ModePage({required this.host});
  final WalkthroughHost host;

  @override
  State<_ModePage> createState() => _ModePageState();
}

class _ModePageState extends State<_ModePage> {
  final _basicNode = FocusNode(debugLabel: 'walkthrough-mode-basic');
  final _advancedNode = FocusNode(debugLabel: 'walkthrough-mode-advanced');

  @override
  void initState() {
    super.initState();
    // The card gives its first button the focus; the remote starts on the
    // choice in use instead (Advanced on a first run, the one picked when
    // Back comes to this page again).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final basic = context.read<AppPreferences>().minimalist;
      (basic ? _basicNode : _advancedNode).requestFocus();
    });
  }

  @override
  void dispose() {
    _basicNode.dispose();
    _advancedNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final host = widget.host;
    final prefs = context.watch<AppPreferences>();
    final basic = prefs.minimalist;
    Future<void> pick(bool minimalist) async {
      await prefs.setMinimalist(minimalist);
      host.next();
    }

    return WalkthroughCard(
      title: tr('How do you want to use VesperTV?'),
      body: tr(
          'Keep it simple, or have everything VesperTV can do. Both play your playlists the same way.'),
      actions: [
        WalkthroughAction(tr('Back'), host.back),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(builder: (context, box) {
            final cards = [
              ModeChoiceCard(
                key: const ValueKey('walkthrough-mode-basic'),
                focusNode: _basicNode,
                icon: Icons.live_tv,
                title: tr('Basic'),
                tagline: tr('Your typical basic IPTV player'),
                lines: ModeStep.basicLines(),
                selected: basic,
                onTap: () => pick(true),
              ),
              ModeChoiceCard(
                key: const ValueKey('walkthrough-mode-advanced'),
                focusNode: _advancedNode,
                icon: Icons.auto_awesome,
                title: tr('Advanced'),
                tagline: tr('The Universal Media Player'),
                lines: ModeStep.advancedLines(),
                selected: !basic,
                onTap: () => pick(false),
              ),
            ];
            if (box.maxWidth < 560) {
              return Column(mainAxisSize: MainAxisSize.min, children: [
                cards[0],
                const SizedBox(height: 10),
                cards[1],
              ]);
            }
            return IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: cards[0]),
                  const SizedBox(width: 14),
                  Expanded(child: cards[1]),
                ],
              ),
            );
          }),
          const SizedBox(height: 10),
          Text(ModeStep.switchLine(),
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white60, fontSize: 12.5)),
        ],
      ),
    );
  }
}

/// One of the two big choices: gold outline on the one in use, a glow where
/// the remote is. OK / a tap picks it.
class ModeChoiceCard extends StatefulWidget {
  const ModeChoiceCard({
    super.key,
    required this.icon,
    required this.title,
    required this.tagline,
    required this.lines,
    required this.selected,
    required this.onTap,
    this.focusNode,
  });

  final IconData icon;
  final String title;
  final String tagline;
  final List<String> lines;
  final bool selected;
  final FocusNode? focusNode;
  final VoidCallback onTap;

  @override
  State<ModeChoiceCard> createState() => _ModeChoiceCardState();
}

class _ModeChoiceCardState extends State<ModeChoiceCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final border = widget.selected
        ? scheme.primary
        : (_focused ? Colors.white : Colors.white24);
    return InkLayer(
      child: InkWell(
        focusNode: widget.focusNode,
        borderRadius: BorderRadius.circular(16),
        onTap: widget.onTap,
        onFocusChange: (f) => setState(() => _focused = f),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            color: _focused
                ? Colors.white12
                : Colors.white.withValues(alpha: 0.04),
            border: Border.all(
                color: border, width: widget.selected || _focused ? 2 : 1),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Icon(widget.icon, size: 26, color: scheme.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(widget.title,
                      style: const TextStyle(
                          fontSize: 19, fontWeight: FontWeight.w700)),
                ),
                if (widget.selected)
                  Icon(Icons.check_circle, size: 20, color: scheme.primary),
              ]),
              const SizedBox(height: 4),
              Text(widget.tagline,
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: scheme.primary)),
              const SizedBox(height: 8),
              for (final line in widget.lines)
                Padding(
                  padding: const EdgeInsets.only(bottom: 3),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Padding(
                        padding: EdgeInsets.only(top: 5, right: 8),
                        child:
                            Icon(Icons.circle, size: 5, color: Colors.white54),
                      ),
                      Expanded(
                        child: Text(line,
                            style: const TextStyle(
                                fontSize: 13,
                                height: 1.3,
                                color: Colors.white70)),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
