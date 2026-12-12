// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../l10n/l10n.dart';
import '../../services/music_server/music_server.dart';
import '../../utils/app_store.dart';
import '../../services/app_preferences.dart';
import '../../services/app_restart.dart';
import '../../services/cloud_sync_service.dart' show describeSyncDevice;
import '../../services/music/music_library.dart';
import '../../services/music/music_player.dart';
import '../../services/music/music_sound.dart';
import '../../services/music/music_taste.dart';
import '../../services/music/ytm_account.dart';
import '../../services/music/ytm_client.dart';
import '../../services/music/ytm_link.dart';
import '../../services/viewer_profile_service.dart';
import '../../widgets/top_notice_overlay.dart';
import '../settings/settings_catalog.dart' show SettingsCatalog;
import '../settings/settings_menu_screen.dart';
import 'music_equalizer_screen.dart';
import 'music_glass_screen.dart';
import 'music_google_sign_in.dart';
import 'music_output_picker.dart';
import 'music_personalize_screen.dart';
import 'music_server_settings.dart';
import 'music_settings_parts.dart';
import 'music_storage_screen.dart';
import 'music_widgets.dart';
import 'spotify_import_screen.dart';

/// Opens V-Musik settings (owner, 2026-12-05: "I also don't see the settings
/// for Musik"): its sections ([MusicSettingsScreen]).
Future<void> openMusicSettings(BuildContext context) =>
    Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => const MusicSettingsScreen(),
        settings: const RouteSettings(name: 'music-settings')));

/// Opens the YouTube Music account page right away (a Sign in prompt, the
/// Library's account tile).
Future<void> openMusicAccount(BuildContext context) =>
    Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => const MusicAccountScreen(),
        settings: const RouteSettings(name: 'music-settings-account')));

/// Signs this profile in to YouTube Music with Google's page on this device
/// (phones, computers, "Sign in on this TV"). The name, null when it didn't
/// happen; says why on screen through [onError].
Future<YtmSignIn?> signInToYouTubeMusicHere(BuildContext context,
    {required void Function(String why) onError}) async {
  final cookies = await MusicGoogleSignIn.open(context);
  if (cookies == null) return null;
  try {
    final signIn = await linkYouTubeMusic(cookies);
    if (signIn == null) onError(tr("Google didn't sign you in. Try again."));
    return signIn;
  } on MusicUnavailable {
    onError(musicUnavailableText());
    return null;
  }
}

/// V-Musik settings, in sections (owner, 2026-12-05, with a music app's
/// settings: "have dedicated sections for settings instead of a plain list
/// we have now"): the account, Playback, Look, Import from Spotify, Storage
/// and App, each opening its own page.
class MusicSettingsScreen extends StatefulWidget {
  const MusicSettingsScreen({super.key});

  @override
  State<MusicSettingsScreen> createState() => _MusicSettingsScreenState();
}

class _MusicSettingsScreenState extends State<MusicSettingsScreen> {
  final _accounts = YtmAccounts.instance;

  @override
  void initState() {
    super.initState();
    _accounts.addListener(_changed);
    MusicPlayer.instance.restore();
    unawaited(_accounts.load());
  }

  @override
  void dispose() {
    _accounts.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _open(Widget page, String name) =>
      Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => page, settings: RouteSettings(name: name)));

  /// What Personalize holds: "2 genres · 5 artists · 1 country".
  static String _tasteLine() {
    final taste = MusicLibrary.instance?.taste;
    if (taste == null || taste.isEmpty) {
      return tr('Pick genres, artists and countries you like');
    }
    return [
      if (taste.genres.isNotEmpty)
        tr('Genres: {n}', {'n': '${taste.genres.length}'}),
      if (taste.artists.isNotEmpty)
        tr('Artists: {n}', {'n': '${taste.artists.length}'}),
      if (taste.countries.isNotEmpty)
        taste.countries.map(MusicTaste.flagOf).join(' '),
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final tv = context.watch<AppPreferences?>()?.isTelevision ?? false;
    final phone = !tv && MediaQuery.sizeOf(context).width < 600;
    final signIn = _accounts.current;
    final signedIn = signIn != null && !signIn.expired;
    return MusicSettingsPage(
      title: tr('V-Musik settings'),
      children: [
        // Apple plays from a V-Musik server (the box's own account, if any):
        // no sign-in, no import of its own.
        if (!kAppStoreBinary)
          MusicSettingsSection(
            autofocus: tv,
            icon: Icons.account_circle_outlined,
            leading: signedIn
                ? MusicArt(
                    url: signIn.photo,
                    size: 46,
                    round: true,
                    icon: Icons.person)
                : null,
            title: signedIn
                ? signIn.name ?? 'YouTube Music'
                : tr('YouTube Music account'),
            subtitle: signedIn
                ? signIn.handle ?? tr('Signed in to YouTube Music')
                : signIn != null
                    ? tr('Signed out by YouTube Music: sign in again')
                    : tr(
                        'Optional: your own Quick picks, playlists and library'),
            onTap: () => unawaited(
                _open(const MusicAccountScreen(), 'music-settings-account')),
          ),
        // Every build, Apple too (its suggestions come from the V-Musik
        // server): the picks a Home starts from.
        MusicSettingsSection(
          key: const ValueKey('music-settings-personalize'),
          autofocus: kAppStoreBinary && tv,
          icon: Icons.favorite_border,
          title: tr('Personalize'),
          subtitle: _tasteLine(),
          onTap: () => unawaited(openMusicPersonalize(context).then((_) {
            if (mounted) setState(() {});
          })),
        ),
        MusicSettingsSection(
          icon: Icons.graphic_eq,
          title: tr('Playback'),
          subtitle: tr('Sound, equalizer and what plays next'),
          onTap: () => unawaited(_open(
              const MusicPlaybackSettingsScreen(), 'music-settings-playback')),
        ),
        MusicSettingsSection(
          icon: Icons.auto_awesome_outlined,
          title: tr('Look'),
          subtitle:
              phone ? tr('Glass, the bars and Now playing') : tr('Now playing'),
          onTap: () =>
              unawaited(_open(const MusicLookScreen(), 'music-settings-look')),
        ),
        // Everything V-Musik has lives here (owner, 2026-12-05: "almost as
        // if V-Musik is a standalone app within Vesper").
        if (!kAppStoreBinary)
          MusicSettingsSection(
            icon: Icons.move_down,
            title: tr('Import from Spotify'),
            subtitle: tr(
                'Your whole library, one playlist, or through YouTube Music'),
            onTap: () => unawaited(openSpotifyImport(context)),
          ),
        MusicSettingsSection(
          icon: Icons.storage_rounded,
          title: tr('Storage'),
          subtitle: tr('What V-Musik keeps, and cleaning up'),
          onTap: () => unawaited(
              _open(const MusicStorageScreen(), 'music-settings-storage')),
        ),
        // This device shares its V-Musik with VesperTV on an iPhone, iPad or
        // Apple TV (dev-notes/vmusik-server.md). Never in an App Store build.
        if (!kAppStoreBinary && MusicServer.instance != null)
          MusicSettingsSection(
            icon: Icons.cast_connected_outlined,
            title: tr('V-Musik server'),
            subtitle: MusicServer.instance!.on
                ? tr('On')
                : tr('Play this V-Musik on an iPhone, iPad or Apple TV'),
            onTap: () => unawaited(_open(
                const MusicServerSettingsScreen(), 'music-settings-server')),
          ),
        if (AppPreferences.musicOpens)
          MusicSettingsSection(
            icon: Icons.tune,
            title: tr('App'),
            subtitle: tr('Startup and language'),
            onTap: () => unawaited(
                _open(const MusicAppSettingsScreen(), 'music-settings-app')),
          ),
      ],
    );
  }
}

/// V-Musik settings > Playback: the sound, and what plays when a list ends.
class MusicPlaybackSettingsScreen extends StatelessWidget {
  const MusicPlaybackSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final tv = context.watch<AppPreferences?>()?.isTelevision ?? false;
    final player = MusicPlayer.instance;
    final sound = MusicSound.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([player, sound]),
      builder: (context, _) => MusicSettingsPage(
        title: tr('Playback'),
        children: [
          MusicSettingsCard(
            id: 'playback-sound',
            icon: Icons.graphic_eq,
            title: tr('Sound'),
            subtitle: tr('Equalizer, output and quality'),
            initiallyOpen: true,
            autofocus: tv,
            children: [
              if (!kAppStoreBinary)
                MusicSettingLink(
                  icon: Icons.equalizer,
                  title: tr('Equalizer'),
                  value: sound.eqSummary,
                  onTap: () => unawaited(openMusicEqualizer(context)),
                ),
              if (sound.outputsSupported)
                MusicSettingLink(
                  icon: Icons.speaker_outlined,
                  title: tr('Output'),
                  value: sound.outputSummary,
                  onTap: () => unawaited(showMusicOutputPicker(context)),
                ),
              if (sound.qualitySupported)
                MusicSettingChoice<MusicQuality>(
                  title: tr('Sound quality'),
                  subtitle: MusicSound.qualityDetail(sound.quality),
                  options: [
                    for (final q in MusicQuality.values)
                      (q, MusicSound.qualityLabel(q)),
                  ],
                  value: sound.quality,
                  onChanged: sound.setQuality,
                ),
              MusicSettingSwitch(
                title: tr('Same loudness for every song'),
                subtitle: kAppStoreBinary
                    ? tr('Turns loud songs down to the same level.')
                    : tr("Turns loud songs down to YouTube Music's level."),
                value: player.levelling,
                onChanged: (on) => unawaited(player.setLevelling(on)),
              ),
            ],
          ),
          MusicSettingsCard(
            id: 'playback-listening',
            icon: Icons.queue_music,
            title: tr('Listening'),
            subtitle: tr('What plays when a list ends'),
            children: [
              MusicSettingSwitch(
                title: tr('Keep playing similar songs'),
                subtitle: tr(
                    'When an album or playlist ends, a radio of its last song carries on.'),
                value: player.autoplay,
                onChanged: player.setAutoplay,
              ),
              MusicSettingSwitch(
                title: tr('Keep playing after leaving V-Musik'),
                subtitle: tr(
                    'Off: the music pauses when you go back from V-Musik.'),
                value: player.keepAfterLeaving,
                onChanged: player.setKeepAfterLeaving,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// V-Musik settings > App: what VesperTV opens on, and its language.
class MusicAppSettingsScreen extends StatelessWidget {
  const MusicAppSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final prefs = context.watch<AppPreferences?>();
    final tv = prefs?.isTelevision ?? false;
    final language = SettingsCatalog.languageLabel(prefs?.language ?? 'auto');
    return MusicSettingsPage(
      title: tr('App'),
      children: [
        MusicSettingsCard(
          id: 'app-startup',
          icon: Icons.power_settings_new,
          title: tr('Startup'),
          subtitle: tr('What VesperTV opens on'),
          initiallyOpen: true,
          autofocus: tv,
          children: [
            // Owner, 2026-12-09: V-Musik as its own app without a second
            // APK. V-Musik plays itself here (never Apple's server-only).
            if (AppPreferences.musicSupported)
              MusicSettingSwitch(
                title: tr('Music only'),
                subtitle: tr(
                    'VesperTV opens on V-Musik alone: no live TV, movies, shows or guide updates. Profiles, sync and the V-Musik server keep working.'),
                value: AppPreferences.musicOnly,
                onChanged: prefs == null
                    ? null
                    : (on) => unawaited(_setMusicOnly(context, prefs, on)),
              ),
            if (!AppPreferences.musicOnly)
              MusicSettingSwitch(
                title: tr('Open VesperTV on V-Musik'),
                subtitle: tr(
                    'This device only (never synced). No channel plays at start.'),
                value: prefs?.startSection == 'music',
                onChanged: (on) => prefs?.setStartSection(on ? 'music' : 'tv'),
              ),
          ],
        ),
        // Music only: VesperTV's own Settings (profiles, sync, backups,
        // updates, language) have no other way in.
        if (AppPreferences.musicOnly)
          MusicSettingsCard(
            id: 'app-vespertv',
            icon: Icons.settings_outlined,
            title: tr('VesperTV settings'),
            subtitle: tr('Profiles, sync, backups and updates'),
            children: [
              MusicSettingLink(
                icon: Icons.settings_outlined,
                title: tr('VesperTV settings'),
                onTap: () => unawaited(_openVesperSettings(context)),
              ),
            ],
          ),
        MusicSettingsCard(
          id: 'app-language',
          icon: Icons.translate,
          title: tr('Language'),
          subtitle: language,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 4, 10, 6),
              child: Text(
                  tr("V-Musik speaks VesperTV's language ({language}). Change it in VesperTV's Settings.",
                      {'language': language}),
                  style:
                      const TextStyle(color: MusicStyle.muted, fontSize: 14.5)),
            ),
          ],
        ),
      ],
    );
  }
}

/// Music only on / off: asked first, then the app starts again (the live
/// TV / catalog / guide work is decided at launch, main.dart).
Future<void> _setMusicOnly(
    BuildContext context, AppPreferences prefs, bool on) async {
  if (on == AppPreferences.musicOnly) return;
  final restart = await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(on ? tr('Turn on Music only?') : tr('Turn off Music only?')),
      content:
          Text(tr('VesperTV restarts to apply it. Music playing now stops.')),
      actions: [
        TextButton(
            autofocus: true,
            onPressed: () => Navigator.of(dialog).pop(false),
            child: Text(tr('Cancel'))),
        TextButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(tr('Restart now'))),
      ],
    ),
  );
  if (restart != true) return;
  await prefs.setMusicOnly(on);
  debugPrint('MusicOnly: turned ${on ? 'on' : 'off'}, restarting');
  await MusicPlayer.instance.stop();
  await restartApp();
}

/// VesperTV's Settings, behind the same PIN gate as every other way in.
Future<void> _openVesperSettings(BuildContext context) async {
  final viewers = context.read<ViewerProfileService?>();
  if (viewers != null && !await viewers.requireUnlock(context)) return;
  if (!context.mounted) return;
  await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const SettingsMenuScreen()));
}

/// V-Musik settings > YouTube Music account: sign in (on this device, or
/// with a phone for a TV), the history switch, sign out.
class MusicAccountScreen extends StatefulWidget {
  const MusicAccountScreen({super.key});

  @override
  State<MusicAccountScreen> createState() => _MusicAccountScreenState();
}

class _MusicAccountScreenState extends State<MusicAccountScreen> {
  final _accounts = YtmAccounts.instance;

  /// Use your phone: the server waiting for the phone, and its QR.
  YtmLinkServer? _server;
  String? _qr;
  bool _busy = false;
  String? _error;
  final _firstNode = FocusNode(debugLabel: 'music-settings-first');
  final _cancelNode = FocusNode(debugLabel: 'music-settings-cancel');

  /// "Sign in on this TV": the remote comes back to it from Google's page
  /// (apple session on 1198: nothing showed focus after Back).
  final _hereNode = FocusNode(debugLabel: 'music-settings-here');

  @override
  void initState() {
    super.initState();
    _accounts.addListener(_changed);
    unawaited(_accounts.load());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _tv) _firstNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _accounts.removeListener(_changed);
    unawaited(_server?.stop());
    _firstNode.dispose();
    _cancelNode.dispose();
    _hereNode.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  bool get _tv => context.read<AppPreferences?>()?.isTelevision ?? false;

  Future<void> _signInHere() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final signIn =
        await signInToYouTubeMusicHere(context, onError: (why) => _error = why);
    if (!mounted) return;
    setState(() => _busy = false);
    if (signIn != null) {
      _signedIn(signIn);
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_tv) return;
        (_hereNode.context != null ? _hereNode : _firstNode).requestFocus();
      });
    }
  }

  void _signedIn(YtmSignIn signIn) {
    TopNotice.show(
        tr('Signed in as {name}.', {'name': signIn.name ?? 'YouTube Music'}));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _tv) _firstNode.requestFocus();
    });
  }

  Future<void> _usePhone() async {
    setState(() => _error = null);
    final label = await describeSyncDevice();
    final server =
        YtmLinkServer(viewerId: _accounts.viewer(), tvName: label.name);
    final url = await server.start();
    if (!mounted) {
      unawaited(server.stop());
      return;
    }
    if (url == null) {
      setState(() => _error =
          tr("This device has no Wi-Fi address, so a phone can't reach it."));
      return;
    }
    setState(() {
      _server = server;
      _qr = url;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _cancelNode.requestFocus();
    });
    final signIn = await server.result;
    if (!mounted) return;
    setState(() {
      _server = null;
      _qr = null;
    });
    if (signIn != null) {
      _signedIn(signIn);
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _tv) _firstNode.requestFocus();
      });
    }
  }

  Future<void> _signOut() async {
    await _accounts.unlink();
    TopNotice.show(tr('Signed out of YouTube Music on this device.'));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _tv) _firstNode.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    final tv = context.watch<AppPreferences?>()?.isTelevision ?? false;
    final accent = Theme.of(context).colorScheme.primary;
    return MusicSettingsPage(
      title: tr('YouTube Music account'),
      children: [..._account(tv: tv, accent: accent)],
    );
  }

  Widget _switch({
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
    FocusNode? focusNode,
  }) =>
      SwitchListTile(
        focusNode: focusNode,
        contentPadding: const EdgeInsets.symmetric(horizontal: 8),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(MusicStyle.corner)),
        title: Text(title,
            style: const TextStyle(color: Colors.white, fontSize: 16.5)),
        subtitle: Text(subtitle,
            style: const TextStyle(color: MusicStyle.muted, fontSize: 14)),
        value: value,
        onChanged: onChanged,
      );

  Widget _text(String text, {Color color = MusicStyle.muted}) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
        child: Text(text, style: TextStyle(color: color, fontSize: 15)),
      );

  List<Widget> _account({required bool tv, required Color accent}) {
    final qr = _qr;
    if (qr != null) {
      return [
        Center(
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(MusicStyle.corner)),
            child: QrImageView(data: qr, size: 220),
          ),
        ),
        const SizedBox(height: 16),
        _text(
            tr('Scan this with an Android phone that has VesperTV, on the same Wi-Fi as this TV. Sign in to Google there: the sign-in comes straight here.'),
            color: Colors.white70),
        if (MusicGoogleSignIn.supported)
          _text(tr('On an iPhone, use Sign in on this TV.')),
        const Row(children: [
          SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2)),
        ]),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton(
            focusNode: _cancelNode,
            onPressed: () => unawaited(_server?.stop()),
            child: Text(tr('Cancel')),
          ),
        ),
      ];
    }
    final signIn = _accounts.current;
    final privacy = _text(tr(
        'The sign-in stays on this device, for this profile only. It never goes into sync, backups, Transfer or Send log, and never to VesperTV.'));
    if (signIn != null && !signIn.expired) {
      return [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
          child: Row(children: [
            MusicArt(
                url: signIn.photo, size: 56, round: true, icon: Icons.person),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(signIn.name ?? 'YouTube Music',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.w600)),
                  Text(signIn.handle ?? tr('Signed in to YouTube Music'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: MusicStyle.muted, fontSize: 14.5)),
                ],
              ),
            ),
          ]),
        ),
        _switch(
          focusNode: _firstNode,
          title: tr('Add songs played here to my YouTube history'),
          subtitle: tr(
              "YouTube Music's own Quick picks then learn from what you play in V-Musik."),
          value: signIn.history,
          onChanged: (on) => unawaited(_accounts.setHistory(on)),
        ),
        const SizedBox(height: 8),
        privacy,
        Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: OutlinedButton.icon(
              onPressed: () => unawaited(_signOut()),
              icon: const Icon(Icons.logout),
              label: Text(tr('Sign out')),
            ),
          ),
        ),
      ];
    }
    final phoneButton = tv || Platform.isLinux;
    final hereButton = MusicGoogleSignIn.supported;
    final buttons = <Widget>[
      if (phoneButton)
        FilledButton.icon(
          focusNode: _firstNode,
          onPressed: _busy ? null : () => unawaited(_usePhone()),
          icon: const Icon(Icons.qr_code),
          label: Text(tr('Use your phone')),
        ),
      if (hereButton)
        (phoneButton
            ? OutlinedButton.icon(
                focusNode: _hereNode,
                onPressed: _busy ? null : () => unawaited(_signInHere()),
                icon: const Icon(Icons.login),
                label: Text(tr('Sign in on this TV')),
              )
            : FilledButton.icon(
                focusNode: _firstNode,
                onPressed: _busy ? null : () => unawaited(_signInHere()),
                icon: const Icon(Icons.login),
                label: Text(tr('Sign in with Google')),
              )),
    ];
    return [
      if (signIn != null)
        _text(
            tr(
                'YouTube Music signed this device out. Sign in again to see your own music.'),
            color: const Color(0xFFF2C94C))
      else
        _text(
            tr('Optional: sign in to see your own Quick picks and mixes, liked songs, playlists, albums and artists from YouTube Music.'),
            color: Colors.white70),
      privacy,
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Wrap(spacing: 12, runSpacing: 10, children: buttons),
      ),
      if (_busy)
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 14, 8, 0),
          child: Row(children: [
            const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: 10),
            Text(tr('Checking with YouTube Music…'),
                style: const TextStyle(color: MusicStyle.muted)),
          ]),
        ),
      if (_error case final error?)
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 14, 8, 0),
          child: Text(error, style: TextStyle(color: accent, fontSize: 15)),
        ),
      if (signIn != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
          child: Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => unawaited(_signOut()),
              child: Text(tr('Sign out')),
            ),
          ),
        ),
    ];
  }
}

/// Phone: opened by a TV's "Use your phone" page. Signs in to Google here
/// and sends the sign-in to that TV over the Wi-Fi; this phone keeps
/// nothing.
Future<void> openMusicLinkForTv(NavigatorState navigator, YtmLinkCode code) =>
    navigator.push(MaterialPageRoute(
        builder: (_) => MusicLinkForTvScreen(code: code),
        settings: const RouteSettings(name: 'music-link-tv')));

class MusicLinkForTvScreen extends StatefulWidget {
  const MusicLinkForTvScreen({super.key, required this.code});

  final YtmLinkCode code;

  @override
  State<MusicLinkForTvScreen> createState() => _MusicLinkForTvScreenState();
}

class _MusicLinkForTvScreenState extends State<MusicLinkForTvScreen> {
  bool _busy = false;
  String? _done;
  String? _error;

  String get _tvName => widget.code.tvName;

  Future<void> _go() async {
    setState(() => _error = null);
    final cookies = await MusicGoogleSignIn.open(context);
    if (cookies == null || !mounted) return;
    setState(() => _busy = true);
    String? error;
    String? done;
    try {
      final name = await sendSignInToTv(widget.code, cookies);
      done = name.isEmpty ? 'YouTube Music' : name;
    } on YtmLinkRefused catch (e) {
      error = e.google
          ? tr("Google didn't sign you in. Try again.")
          : tr(
              "The TV didn't take it. Open Use your phone on the TV again and scan its new QR.");
    } catch (_) {
      error = tr("Couldn't reach {tv}. Is this phone on the same Wi-Fi?",
          {'tv': _tvName});
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _done = done;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final done = _done;
    return Scaffold(
      backgroundColor: MusicStyle.background,
      appBar: AppBar(
        backgroundColor: MusicStyle.background,
        foregroundColor: Colors.white,
        title: Text(tr('YouTube Music account')),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(22, 18, 22, 40),
        children: [
          Icon(done == null ? Icons.tv : Icons.check_circle,
              size: 56, color: accent),
          const SizedBox(height: 16),
          Text(
              done == null
                  ? tr('Sign in to YouTube Music for {tv}', {'tv': _tvName})
                  : tr('Done: {name} is signed in on {tv}.',
                      {'name': done, 'tv': _tvName}),
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.w600)),
          const SizedBox(height: 12),
          if (done == null) ...[
            Text(
                tr('Your Google sign-in goes straight to the TV over your Wi-Fi. This phone keeps nothing.'),
                style: const TextStyle(color: MusicStyle.muted, fontSize: 16)),
            const SizedBox(height: 22),
            if (!MusicGoogleSignIn.supported)
              Text(tr("This device can't show Google's sign-in page."),
                  style: TextStyle(color: accent))
            else
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.icon(
                  autofocus: true,
                  onPressed: _busy ? null : () => unawaited(_go()),
                  icon: const Icon(Icons.login),
                  label: Text(tr('Sign in with Google')),
                ),
              ),
            if (_busy)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Row(children: [
                  const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(width: 10),
                  Text(tr('Sending to {tv}…', {'tv': _tvName}),
                      style: const TextStyle(color: MusicStyle.muted)),
                ]),
              ),
            if (_error case final error?)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child:
                    Text(error, style: TextStyle(color: accent, fontSize: 15)),
              ),
          ] else
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton(
                autofocus: true,
                onPressed: () => Navigator.of(context).pop(),
                child: Text(tr('Close')),
              ),
            ),
        ],
      ),
    );
  }
}
