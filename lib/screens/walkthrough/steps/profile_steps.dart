// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../l10n/l10n.dart';
import '../../../services/app_preferences.dart';
import '../../../services/home_rows.dart';
import '../../../services/parental_pin.dart';
import '../../../services/storage_service.dart';
import '../../../services/viewer_profile_service.dart';
import '../../../utils/tv_theme.dart';
import '../../../widgets/glass_menu.dart';
import '../../../widgets/hold_to_activate.dart';
import '../../../widgets/pin_pad.dart';
import '../../../widgets/profile_card.dart';
import '../../../widgets/settings_scaffold.dart';
import '../../../widgets/tv_dialog_option.dart';
import '../../../widgets/tv_switch_list_tile.dart';
import '../../settings/home_wallpaper_screen.dart';
import '../../settings/profile_editor_screen.dart';
import '../walkthrough_card.dart';
import '../walkthrough_coach.dart';
import '../walkthrough_step.dart';

// The profile and home parts of the first-setup walkthrough (owner,
// 2026-12-11): a profile with a name and a picture, how VesperTV starts, and
// (when it opens on Home) Home's rows and wallpaper. Every page sends the
// viewer into the real screen with a coach line, or calls the setters those
// screens call, so Settings shows exactly what was chosen here.

/// The pages of the profile section, in order.
List<WalkthroughStep> profileWalkthroughSteps() => const [
      ProfileAskStep(),
      ProfileStep(),
      ProfileKidsStep(),
      StartupStep(),
      HomeRowsStep(),
      HomeWallpaperStep(),
    ];

/// True when the viewer said no to "Set up a profile and a home screen?".
bool _declined(WalkthroughAnswers answers) =>
    answers[WalkthroughAnswers.setupProfile] == false;

/// Basic (Minimalist, the walkthrough's `mode` page): no profiles, no Home
/// and no Open on page (Home, Media Hub, Sports Trak are off), so the whole
/// section stays out.
bool _basic(BuildContext context) =>
    context.read<AppPreferences?>()?.minimalist ?? false;

/// Where VesperTV opens: the walkthrough's answer, else what is saved.
String _startOf(BuildContext context, WalkthroughAnswers answers) =>
    answers[WalkthroughAnswers.startSection] as String? ??
    context.read<AppPreferences>().effectiveStartSection;

/// "Set up a profile and a home screen?" Yes / No. No asks to confirm, then
/// leaves the section (the home pages too) for the sports part.
class ProfileAskStep extends WalkthroughStep {
  const ProfileAskStep();
  @override
  String get id => 'profile_ask';
  @override
  String get section => 'profile';
  @override
  bool available(BuildContext context, WalkthroughAnswers answers) =>
      !_basic(context);
  @override
  Widget build(BuildContext context, WalkthroughHost host) =>
      _ProfileAsk(host: host);
}

class _ProfileAsk extends StatelessWidget {
  const _ProfileAsk({required this.host});
  final WalkthroughHost host;

  Future<void> _no(BuildContext context) async {
    final skip = await showGlassMenu<bool>(
      context: context,
      builder: (ctx) => GlassMenuDialog(
        title: Text(tr('Skip the profile setup?')),
        children: [
          Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: Text(tr('You can do this later in Settings > Profiles.'))),
          TvDialogOption(
              autofocus: true,
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(tr('Skip it'))),
          TvDialogOption(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(tr('Set up my profile'))),
        ],
      ),
    );
    if (skip == null) return; // dismissed: stay on the question
    host.answers[WalkthroughAnswers.setupProfile] = !skip;
    if (skip) {
      host.skipSection();
    } else {
      host.next();
    }
  }

  @override
  Widget build(BuildContext context) => WalkthroughCard(
        title: tr('Set up a profile and a home screen?'),
        body: tr(
            'Give yourself a name and a picture, and choose what VesperTV shows first when it opens.'),
        actions: [
          WalkthroughAction(tr('Yes'), () {
            host.answers[WalkthroughAnswers.setupProfile] = true;
            host.next();
          }, primary: true),
          WalkthroughAction(tr('No'), () => _no(context)),
        ],
      );
}

/// Name + picture through the profile editor. On a fresh install this is the
/// main profile: renaming it and giving it a photo is the point; another
/// profile only when the viewer asks for one.
class ProfileStep extends WalkthroughStep {
  const ProfileStep();
  @override
  String get id => 'profile';
  @override
  String get section => 'profile';
  @override
  bool available(BuildContext context, WalkthroughAnswers answers) =>
      !_declined(answers) && !_basic(context);
  @override
  Widget build(BuildContext context, WalkthroughHost host) =>
      _ProfilePage(host: host);
}

class _ProfilePage extends StatelessWidget {
  const _ProfilePage({required this.host});
  final WalkthroughHost host;

  Future<void> _edit(BuildContext context) async {
    final viewers = context.read<ViewerProfileService>();
    final profile = viewers.active;
    // The editor's own rule: a kids profile in use asks the PIN first.
    if (viewers.isActiveRestricted &&
        (!await promptForPin(context) || !context.mounted)) {
      return;
    }
    await host.openScreen(
        MaterialPageRoute<void>(
            builder: (_) => SwallowHeldActivate(
                child: ProfileDetailScreen(profileId: profile.id))),
        coach: withWalkthroughLanHint(tr(
            'Type your name and save it, then pick a picture: send one from your phone or choose a photo. Back when you are done.')));
  }

  Future<void> _add(BuildContext context) async {
    final viewers = context.read<ViewerProfileService>();
    if (!await viewers.requireUnlock(context) || !context.mounted) return;
    await host.openScreen(
        MaterialPageRoute<void>(builder: (_) => const AddProfileScreen()),
        coach:
            tr('Name the new profile and create it. Back when you are done.'));
  }

  @override
  Widget build(BuildContext context) {
    final viewers = context.watch<ViewerProfileService>();
    final profile = viewers.active;
    return WalkthroughCard(
      title: tr('Your profile'),
      body: tr(
          'Give your profile a name and a picture. Each profile keeps its own favourites, history and settings.'),
      picture: FittedBox(
          child: ProfilePortrait(profile: profile, width: 96, height: 126)),
      actions: [
        WalkthroughAction(tr('Edit my profile'), () => _edit(context),
            primary: true),
        WalkthroughAction(tr('Add another profile'), () => _add(context)),
        WalkthroughAction(tr('Next'), host.next),
      ],
      child: Text(profile.displayName,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
    );
  }
}

/// "Is there a child watching?" A kids profile through the real Add Profile
/// page (Kids profile already on), after the household PIN is set.
class ProfileKidsStep extends WalkthroughStep {
  const ProfileKidsStep();
  @override
  String get id => 'profile_kids';
  @override
  String get section => 'profile';
  @override
  bool available(BuildContext context, WalkthroughAnswers answers) =>
      answers[WalkthroughAnswers.setupProfile] == true && !_basic(context);
  @override
  Widget build(BuildContext context, WalkthroughHost host) =>
      _ProfileKidsPage(host: host);
}

class _ProfileKidsPage extends StatelessWidget {
  const _ProfileKidsPage({required this.host});
  final WalkthroughHost host;

  Future<void> _add(BuildContext context) async {
    final viewers = context.read<ViewerProfileService>();
    if (!await viewers.requireUnlock(context) || !context.mounted) return;
    // A kids profile needs the household PIN: set it first when none exists.
    if (!context.read<ParentalPin>().isSet &&
        (!await setupPinFlow(context) || !context.mounted)) {
      return;
    }
    await host.openScreen(
        MaterialPageRoute<void>(
            builder: (_) => const AddProfileScreen(kids: true)),
        coach: tr(
            'Name the kids profile and pick a colour, then create it. Back when you are done.'));
  }

  @override
  Widget build(BuildContext context) {
    final kids = [
      for (final p in context.watch<ViewerProfileService>().profiles)
        if (p.isRestricted) p
    ];
    return WalkthroughCard(
      title: tr('Is there a child watching?'),
      body: tr(
          'A kids profile only shows the groups you allow, and its settings ask for your PIN.'),
      actions: [
        WalkthroughAction(
            tr(kids.isEmpty
                ? 'Add a kids profile'
                : 'Add another kids profile'),
            () => _add(context),
            primary: kids.isEmpty),
        WalkthroughAction(tr(kids.isEmpty ? 'Skip' : 'Next'), host.next,
            primary: kids.isNotEmpty),
      ],
      child: kids.isEmpty
          ? null
          : Wrap(alignment: WrapAlignment.center, spacing: 12, children: [
              for (final p in kids)
                Column(mainAxisSize: MainAxisSize.min, children: [
                  ProfilePortrait(profile: p, width: 64, height: 84),
                  const SizedBox(height: 4),
                  Text(p.displayName),
                ]),
            ]),
    );
  }
}

/// "Show Who's watching? at launch" and "Open VesperTV on": the settings
/// Profiles and Startup show afterwards.
class StartupStep extends WalkthroughStep {
  const StartupStep();
  @override
  String get id => 'startup';
  @override
  String get section => 'profile';
  @override
  bool available(BuildContext context, WalkthroughAnswers answers) =>
      !_declined(answers) && !_basic(context);
  @override
  Widget build(BuildContext context, WalkthroughHost host) =>
      _StartupPage(host: host);
}

class _StartupPage extends StatelessWidget {
  const _StartupPage({required this.host});
  final WalkthroughHost host;

  @override
  Widget build(BuildContext context) {
    final prefs = context.watch<AppPreferences>();
    final selected = host.answers[WalkthroughAnswers.startSection] as String? ??
        prefs.effectiveStartSection;
    return WalkthroughCard(
      title: tr('How VesperTV starts'),
      body: tr('Choose what you see when VesperTV opens.'),
      actions: [
        WalkthroughAction(tr('Next'), () {
          host.answers[WalkthroughAnswers.startSection] = selected;
          host.next();
        }, primary: true),
      ],
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        TvSwitchListTile(
          title: Text(tr('Launch with profiles selector')),
          subtitle: Text(tr(
              'Choose a profile after the splash, before the app opens. Applies from the next start.')),
          value: prefs.launchWithProfiles,
          onChanged: prefs.setLaunchWithProfiles,
        ),
        const SizedBox(height: 12),
        Text(tr('Open VesperTV on'),
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (id, label) in prefs.availableStartSections)
                _Choice(
                    // V-Musik is a name, the others are words.
                    label: id == 'music' ? label : tr(label),
                    selected: id == selected,
                    onTap: () {
                      prefs.setStartSection(id);
                      host.answers[WalkthroughAnswers.startSection] = id;
                    }),
            ]),
      ]),
    );
  }
}

/// One pick among several: gold-filled when chosen.
class _Choice extends StatelessWidget {
  const _Choice(
      {required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Semantics(
      selected: selected,
      child: selected
          ? FilledButton.icon(
              onPressed: onTap,
              icon: const Icon(Icons.check, size: 18),
              label: Text(label))
          : OutlinedButton(onPressed: onTap, child: Text(label)));
}

/// Home's rows (only when VesperTV opens on Home).
class HomeRowsStep extends WalkthroughStep {
  const HomeRowsStep();
  @override
  String get id => 'home_rows';
  @override
  String get section => 'home';
  @override
  bool available(BuildContext context, WalkthroughAnswers answers) =>
      !_declined(answers) &&
      !_basic(context) &&
      !context.read<AppPreferences>().homeHidden &&
      _startOf(context, answers) == 'home';
  @override
  Widget build(BuildContext context, WalkthroughHost host) => WalkthroughCard(
        title: tr('Home rows'),
        body: tr(
            'Home shows rows: your recent channels, favourites, movies and more. Choose the ones you want to see.'),
        actions: [
          WalkthroughAction(
              tr('Choose rows'),
              () => host.openScreen(
                  MaterialPageRoute<void>(builder: (_) => const HomeRowsPage()),
                  coach: tr(
                      'Switch off the rows you do not want. Back when you are done.')),
              primary: true),
          WalkthroughAction(tr('Next'), host.next),
        ],
      );
}

/// Every Home row with a switch (what Home's own "Home rows" menu shows),
/// saved as each one changes.
class HomeRowsPage extends StatefulWidget {
  const HomeRowsPage({super.key});
  @override
  State<HomeRowsPage> createState() => _HomeRowsPageState();
}

class _HomeRowsPageState extends State<HomeRowsPage> {
  late final StorageService _storage = context.read<StorageService>();
  late final HomeRows _rows = HomeRows.load(_storage);

  Future<void> _toggle(HomeRowKind kind, bool shown) async {
    setState(() => _rows.setHidden(kind, !shown));
    await _rows.save(_storage);
    HomeRows.editedElsewhere.value++;
  }

  @override
  Widget build(BuildContext context) => withTvThemeIfNeeded(
      context,
      (context) => SettingsScaffold(
          title: tr('Home rows'),
          body: ListView(padding: const EdgeInsets.all(16), children: [
            for (final kind in _rows.offered)
              TvSwitchListTile(
                  title: Text(tr(kind.title)),
                  value: !_rows.hidden.contains(kind),
                  onChanged: (v) => _toggle(kind, v)),
          ])));
}

/// Home's wallpaper, optional.
class HomeWallpaperStep extends WalkthroughStep {
  const HomeWallpaperStep();
  @override
  String get id => 'home_wallpaper';
  @override
  String get section => 'home';
  @override
  bool available(BuildContext context, WalkthroughAnswers answers) =>
      !_declined(answers) &&
      !_basic(context) &&
      !context.read<AppPreferences>().homeHidden &&
      _startOf(context, answers) == 'home';
  @override
  Widget build(BuildContext context, WalkthroughHost host) => WalkthroughCard(
        title: tr('Home wallpaper'),
        body: tr(
            'Put a picture of your own behind Home. You can send it from your phone. This is optional.'),
        actions: [
          WalkthroughAction(
              tr('Choose a wallpaper'),
              () => host.openScreen(
                  MaterialPageRoute<void>(
                      builder: (ctx) => withTvThemeIfNeeded(
                          ctx, (_) => const HomeWallpaperScreen())),
                  coach: withWalkthroughLanHint(tr(
                      'Pick a picture, or send one from your phone. Back when you are done.'))),
              primary: true),
          WalkthroughAction(tr('Next'), host.next),
        ],
      );
}
