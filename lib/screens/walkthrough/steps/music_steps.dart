// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../l10n/l10n.dart';
import '../../../services/app_preferences.dart';
import '../../../services/music/music_player.dart';
import '../../../utils/app_store.dart';
import '../../music/music_personalize_screen.dart';
import '../../music/music_settings_screen.dart';
import '../../music/spotify_import_screen.dart';
import '../walkthrough_card.dart';
import '../walkthrough_step.dart';

/// The walkthrough's V-Musik part (plan section 9, owner: "Do you want to
/// link a YouTube music account or import your Spotify"): sign in for the
/// viewer's own quick picks and library, or import from Spotify, or skip.
/// Both buttons open V-Musik's own pages (the account page has the phone
/// QR for a TV box), so what is set here is what V-Musik settings shows.
///
/// Only where V-Musik is ([MusicPlayer.supported]: Android, computers) and
/// its tab isn't hidden. Never in an App Store build: walkthrough_steps.dart
/// lists [MusicStep] behind `if (!kAppStoreBinary)` (the const), so none of
/// this reaches an Apple binary. Android names the account it signs in to
/// ([namesAccount], owner 2026-12-12: "The No YouTube mentions are for Apple
/// build ... connect your YT music account to import its content on
/// Android only"); computers keep the plain words. Both texts are in the
/// Streams maps, which App Store builds never read.
class MusicStep extends WalkthroughStep {
  const MusicStep();

  @override
  String get id => 'music';

  @override
  String get section => 'music';

  /// Tests: act as a device with V-Musik, or not; null = the real check.
  @visibleForTesting
  static bool? debugSupported;

  @override
  bool available(BuildContext context, WalkthroughAnswers answers) {
    if (kAppStoreBinary) return false;
    if (!(debugSupported ?? MusicPlayer.supported)) return false;
    return !(context.read<AppPreferences?>()?.hideMusic ?? false);
  }

  static Route<void> signInRoute() => MaterialPageRoute<void>(
      builder: (_) => const MusicAccountScreen(),
      settings: const RouteSettings(name: 'music-settings-account'));

  static Route<void> spotifyRoute() => MaterialPageRoute<void>(
      builder: (_) => const SpotifyImportScreen(),
      settings: const RouteSettings(name: 'music-spotify'));

  /// V-Musik settings > Personalize (genres, countries, artists): a start
  /// for a listener with no account and nothing to import.
  static Route<void> personalizeRoute() => MaterialPageRoute<void>(
      builder: (_) => const MusicPersonalizeScreen(),
      settings: const RouteSettings(name: 'music-personalize'));

  static String coach() => tr('When you are done here, press Back to go on.');

  /// Android: the page says the sign-in is the viewer's YouTube Music
  /// account. Every other build keeps "Sign in" and the plain text.
  static bool get namesAccount =>
      !kAppStoreBinary && defaultTargetPlatform == TargetPlatform.android;

  @override
  Widget build(BuildContext context, WalkthroughHost host) =>
      _MusicPage(host: host);
}

class _MusicPage extends StatefulWidget {
  const _MusicPage({required this.host});

  final WalkthroughHost host;

  @override
  State<_MusicPage> createState() => _MusicPageState();
}

class _MusicPageState extends State<_MusicPage> {
  /// Came back from sign-in or the import: Next leads.
  bool _visited = false;

  Future<void> _open(Route<void> route) async {
    await widget.host.openScreen<void>(route, coach: MusicStep.coach());
    if (mounted) setState(() => _visited = true);
  }

  @override
  Widget build(BuildContext context) {
    final account = MusicStep.namesAccount;
    final signIn = WalkthroughAction(
        account ? tr('Connect YouTube Music') : tr('Sign in'),
        () => unawaited(_open(MusicStep.signInRoute())),
        primary: !_visited);
    final spotify = kAppStoreBinary
        ? null
        : WalkthroughAction(tr('Import from Spotify'),
            () => unawaited(_open(MusicStep.spotifyRoute())));
    return WalkthroughCard(
      title: 'V-Musik',
      body: kAppStoreBinary
          ? ''
          : account
              ? tr(
                  'V-Musik is the music tab. Connect your YouTube Music account to bring in your quick picks, playlists, likes and library, or import your Spotify playlists. Both are optional and stay in V-Musik settings.')
              : tr(
                  'V-Musik is the music tab. Sign in for your own quick picks, playlists and library, or bring your Spotify playlists. Both are optional and stay in V-Musik settings.'),
      actions: [
        if (_visited)
          WalkthroughAction(tr('Next'), widget.host.next, primary: true),
        signIn,
        if (spotify != null) spotify,
        WalkthroughAction(tr('Personalize'),
            () => unawaited(_open(MusicStep.personalizeRoute()))),
        if (!_visited)
          WalkthroughAction(tr('Skip V-Musik'), widget.host.skipSection),
      ],
    );
  }
}
