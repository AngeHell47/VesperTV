// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../utils/app_store.dart';
import '../../services/music/music_home.dart';
import '../../services/music/music_library.dart';
import '../../services/music/music_models.dart';
import '../../services/music/music_player.dart';
import '../../services/music/music_taste.dart';
import '../../services/music/spotify_library_import.dart';
import '../../services/music/ytm_account.dart';
import '../../services/music/music_catalog.dart';
import '../../services/music/ytm_library.dart';
import '../../utils/title_search.dart';
import '../../widgets/phone_pill_bar.dart';
import '../../widgets/top_notice_overlay.dart';
import '../../widgets/tv_text_field_gate.dart';
import 'music_menus.dart';
import 'music_page_screen.dart';
import 'music_personalize_screen.dart';
import 'music_settings_screen.dart';
import 'music_widgets.dart';
import 'spotify_import_screen.dart';

/// One of V-Musik's tabs: rows the remote walks (Up past the first one =
/// the tabs, Down past the last = the mini player).
abstract class _RowsTab extends StatefulWidget {
  const _RowsTab(
      {super.key,
      required this.tv,
      this.onUpTop,
      this.onDownEnd,
      this.firstRow});

  final bool tv;
  final VoidCallback? onUpTop;
  final VoidCallback? onDownEnd;
  final MusicFirstRow? firstRow;
}

abstract class _RowsTabState<T extends _RowsTab> extends State<T> {
  final rows = MusicRows();

  /// The Retry button of an empty tab (no rows to land on).
  final retryNode = FocusNode(debugLabel: 'music-retry');

  bool _focusFirst() {
    final first = rows.first;
    if (first != null) {
      first.focus();
      return true;
    }
    if (retryNode.context == null) return false;
    retryNode.requestFocus();
    return true;
  }

  @override
  void initState() {
    super.initState();
    widget.firstRow?.attach(_focusFirst);
  }

  @override
  void dispose() {
    widget.firstRow?.detach(_focusFirst);
    rows.dispose();
    retryNode.dispose();
    super.dispose();
  }

  /// The rows, top to bottom: (key, widget).
  List<(String, Widget)> buildRows(BuildContext context);

  Widget? emptyOrLoading(BuildContext context) => null;

  Future<void> refresh() async {}

  @override
  Widget build(BuildContext context) {
    final special = emptyOrLoading(context);
    final built = buildRows(context);
    rows.order([for (final (k, _) in built) k]);
    final bottom = 24 + PhonePillInset.of(context);
    final list = SingleChildScrollView(
      padding: EdgeInsets.only(bottom: bottom),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (_, w) in built) w,
          if (special != null) special,
        ],
      ),
    );
    return MusicRowsKeys(
      rows: rows,
      onUpTop: widget.onUpTop,
      onDownEnd: widget.onDownEnd,
      child:
          widget.tv ? list : RefreshIndicator(onRefresh: refresh, child: list),
    );
  }

  /// A row of song / page cards.
  (String, Widget) cards(String key, String title, List<Object> items,
          {String? kicker}) =>
      (
        key,
        MusicCardShelf(
          key: ValueKey('music-shelf-$key'),
          handle: rows.row(key),
          title: title,
          kicker: kicker,
          count: items.length,
          tv: widget.tv,
          cardSize: widget.tv ? 170 : 150,
          card: (context, i, node, size, onFocus) => musicItemCard(
              context, items[i],
              node: node, size: size, onFocus: onFocus),
        )
      );

  /// Songs in columns of four (Square's "Song mixes").
  (String, Widget) grid(String key, String title, List<MusicTrack> songs,
          {String? kicker, bool asList = false}) =>
      (
        key,
        SongGridShelf(
          key: ValueKey('music-grid-$key'),
          handle: rows.row(key),
          title: title,
          kicker: kicker,
          songs: songs,
          tv: widget.tv,
          onPlay: (i) => unawaited(asList
              ? MusicPlayer.instance.playList(songs, start: i, from: title)
              : MusicPlayer.instance.playSong(songs[i])),
          onHold: (song) => unawaited(showSongMenu(context, song)),
        )
      );

  /// A YouTube Music shelf: mostly songs = a grid, else cards. [i] is its
  /// place: two shelves can share a title (New = new releases + charts),
  /// and a key by title alone gave them one widget key and one remote row
  /// (alpha 1195 review).
  (String, Widget) shelf(MusicShelf s, String prefix, int i) {
    final key = '$prefix-$i-${s.title}';
    final songs = s.tracks.toList();
    if (songs.length >= 8 && songs.length == s.items.length) {
      return grid(key, s.title, songs);
    }
    return cards(key, s.title, s.items);
  }

  /// An artist's station: their Mix from YouTube Music (their page's), else
  /// a radio of their song played most.
  Future<void> playStation(MusicStation station) async {
    final name = station.artist.name;
    final from = tr('{artist} station', {'artist': name});
    TopNotice.show(tr('Starting {name}…', {'name': from}),
        duration: const Duration(seconds: 2));
    final id = station.artist.id;
    if (id != null) {
      try {
        final page = await MusicCatalog.current.page(id);
        if (page.radio case final watch?) {
          await MusicPlayer.instance.playRadio(watch, from: from);
          return;
        }
      } on MusicUnavailable {
        // The song radio below.
      }
    }
    await MusicPlayer.instance.playSong(station.seed, from: from);
  }

  (String, Widget) stationCards(String key, List<MusicStation> stations,
          {required String title, String? kicker}) =>
      (
        key,
        MusicCardShelf(
          key: ValueKey('music-stations-$key'),
          handle: rows.row(key),
          title: title,
          kicker: kicker,
          count: stations.length,
          tv: widget.tv,
          cardSize: widget.tv ? 170 : 150,
          card: (context, i, node, size, onFocus) {
            final s = stations[i];
            return MusicCard(
              focusNode: node,
              onFocus: onFocus,
              size: size,
              icon: Icons.radio,
              image: s.seed.thumbnailAt(400),
              title: tr('{artist} station', {'artist': s.artist.name}),
              subtitle: s.artist.name,
              onTap: () => unawaited(playStation(s)),
            );
          },
        )
      );
}

// --- Home ---------------------------------------------------------------------

/// Home: what this profile plays (owner: "Keep it organic with quick picks
/// (based on history)"), then YouTube Music's own shelves.
class MusicHomeTab extends _RowsTab {
  const MusicHomeTab(
      {super.key,
      required super.tv,
      super.onUpTop,
      super.onDownEnd,
      super.firstRow});

  @override
  State<MusicHomeTab> createState() => _MusicHomeTabState();
}

class _MusicHomeTabState extends _RowsTabState<MusicHomeTab> {
  MusicHomeData? _data;
  bool _loading = true;
  int _loads = 0;

  /// The sign-in Home was made with: another one (or none) = load again.
  String? _account = YtmAccounts.instance.active?.key;

  /// Personalize's picks Home was made with (and whether its prompt was put
  /// away): new ones = load again.
  String? _taste = _tasteKey();
  final MusicLibrary? _library = MusicLibrary.instance;

  static String? _tasteKey() {
    final taste = MusicLibrary.instance?.taste;
    return taste == null ? null : '${taste.signature}#${taste.dismissed}';
  }

  @override
  void initState() {
    super.initState();
    YtmAccounts.instance.addListener(_accountChanged);
    _library?.addListener(_libraryChanged);
    unawaited(refresh(first: true));
  }

  @override
  void dispose() {
    YtmAccounts.instance.removeListener(_accountChanged);
    _library?.removeListener(_libraryChanged);
    super.dispose();
  }

  void _libraryChanged() {
    if (!mounted) return;
    final key = _tasteKey();
    if (key == _taste) return;
    _taste = key;
    unawaited(refresh(first: true));
  }

  Future<void> _personalize() async {
    await openMusicPersonalize(context);
  }

  /// Home's "Make V-Musik yours": a gentle offer, never a wall.
  (String, Widget) _tastePrompt() => (
        'taste-prompt',
        Column(
          key: const ValueKey('music-taste-prompt'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(widget.tv ? 28 : 20, 18, 20, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tr('Make V-Musik yours'),
                      style: MusicStyle.shelfTitle(context, tv: widget.tv)),
                  const SizedBox(height: 4),
                  Text(
                      tr('Pick genres, artists and countries you like: Home starts from them.'),
                      style: const TextStyle(
                          color: MusicStyle.muted, fontSize: 15)),
                ],
              ),
            ),
            MusicChips(
              handle: rows.row('taste-prompt'),
              tv: widget.tv,
              selected: 0,
              labels: [tr('Personalize'), tr('Not now')],
              onTap: (i) => i == 0
                  ? unawaited(_personalize())
                  : unawaited(_library?.dismissTastePrompt()),
            ),
          ],
        )
      );

  /// Personalize's rows: the picked artists' stations, the picked genres'
  /// playlists and countries' charts.
  List<(String, Widget)> _tasteRows(MusicHomeData data) => [
        if (data.tasteStations.isNotEmpty)
          stationCards('taste-stations', data.tasteStations,
              title: tr('Your artists'), kicker: tr('From your picks')),
        for (final (i, s) in data.tasteShelves.indexed)
          cards('taste-$i-${s.title}', s.title, s.items,
              kicker: tr('From your picks')),
      ];

  void _accountChanged() {
    if (!mounted) return;
    final key = YtmAccounts.instance.active?.key;
    if (key == _account) {
      setState(() {});
      return;
    }
    _account = key;
    unawaited(refresh());
  }

  @override
  Future<void> refresh({bool first = false}) async {
    MusicHomeData? data;
    try {
      data = await MusicHome.instance.load(refresh: !first);
    } catch (e) {
      // Any error, not only YouTube Music's: Retry, never a spinner for good
      // (alpha 1195 review). A failed refresh keeps what Home showed.
      debugPrint('Music: Home did not load: $e');
    }
    if (!mounted) return;
    final ticket = ++_loads;
    setState(() {
      if (data != null) _data = data;
      _loading = false;
    });
    // Personalize's rows come after Home showed: one rebuild, unless a newer
    // load (another account, new picks, Retry) came meanwhile.
    final more = data?.morePicks;
    if (more != null) {
      final full = await more.catchError((Object _) => null);
      if (!mounted || ticket != _loads || full == null) return;
      setState(() => _data = full);
    }
    if (first && widget.tv) {
      // The pill keeps the remote; Down lands on the first row.
    }
  }

  @override
  Widget? emptyOrLoading(BuildContext context) {
    if (_loading) {
      return const Padding(
          padding: EdgeInsets.all(60),
          child: Center(child: CircularProgressIndicator()));
    }
    final data = _data;
    if (data == null || (!data.organic && data.youtube.isEmpty)) {
      return MusicEmpty(
          icon: Icons.cloud_off,
          text: musicUnavailableText(),
          focusNode: retryNode,
          action: tr('Retry'),
          onAction: () => unawaited(refresh()));
    }
    return null;
  }

  /// Home's chips switch (My genres / Moods & genres), kept with the picks.
  Future<void> _showMoodChips(bool moods) async {
    await MusicLibrary.instance?.setMoodChips(moods);
    if (mounted) setState(() {});
  }

  @override
  List<(String, Widget)> buildRows(BuildContext context) {
    final data = _data;
    final phone = !widget.tv && MediaQuery.sizeOf(context).width < 600;
    final signIn = YtmAccounts.instance.current;
    const header =
        ('header', _MusicPhoneHeader(key: ValueKey('music-phone-header')));
    if (data == null) return [if (phone) header];
    // With genres picked in Personalize: My genres | Moods & genres switch
    // chips lead the row, the list follows ([musicChipItems]).
    final taste = MusicLibrary.instance?.taste ?? MusicTaste.empty;
    final switches = taste.genres.isEmpty
        ? const <String>[]
        : [tr('My genres'), tr('Moods & genres')];
    final moods = musicChipItems(taste, data.moods);
    return [
      // Phones: V-Musik's name and the account button (Square's top row).
      if (phone) header,
      // Apple plays from a V-Musik server: no account of its own here.
      if (!kAppStoreBinary && signIn != null && signIn.expired)
        (
          'signed-out',
          Padding(
            key: const ValueKey('music-signed-out'),
            padding: EdgeInsets.fromLTRB(widget.tv ? 28 : 20, 16, 20, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(tr('YouTube Music signed this device out. Sign in again to see your own music.'),
                    style: const TextStyle(
                        color: Color(0xFFF2C94C), fontSize: 15)),
                MusicChips(
                  handle: rows.row('signed-out'),
                  tv: widget.tv,
                  labels: [tr('Sign in again')],
                  onTap: (_) => unawaited(openMusicAccount(context)),
                ),
              ],
            ),
          )
        ),
      if (moods.isNotEmpty || switches.isNotEmpty)
        (
          'moods',
          MusicChips(
            key: const ValueKey('music-moods'),
            handle: rows.row('moods'),
            tv: widget.tv,
            labels: [...switches, for (final m in moods) m.title],
            selected: switches.isEmpty ? null : (taste.moodChips ? 1 : 0),
            onTap: (i) {
              if (i < switches.length) {
                unawaited(_showMoodChips(i == 1));
                return;
              }
              unawaited(openMusicPage(context, moods[i - switches.length]));
            },
          )
        ),
      if (data.tastePrompt) _tastePrompt(),
      if (!data.organic && !data.signedIn && !data.tastePrompt)
        (
          'welcome',
          Padding(
            key: const ValueKey('music-welcome'),
            padding: EdgeInsets.fromLTRB(widget.tv ? 28 : 20, 18, 20, 0),
            child: Text(
                tr('Play a few songs: your quick picks are made from what you listen to.'),
                style: const TextStyle(color: MusicStyle.muted, fontSize: 15)),
          )
        ),
      if (data.quickPicks.isNotEmpty)
        grid('quick', tr('Quick picks'), data.quickPicks,
            kicker: data.picksFromTaste
                ? tr('Based on your picks')
                : tr('Based on what you play')),
      if (data.listenAgain.isNotEmpty)
        cards('again', tr('Listen again'), data.listenAgain),
      if (data.stations.isNotEmpty)
        stationCards('stations', data.stations,
            title: tr('Your stations'), kicker: tr('Station')),
      if (data.forgotten.isNotEmpty)
        cards('forgotten', tr('Forgotten favourites'), data.forgotten),
      // Signed in: the account's own Home first, the picks after its first
      // two shelves.
      if (!data.signedIn) ..._tasteRows(data),
      for (final (i, s) in data.youtube.indexed) ...[
        shelf(s, 'yt', i),
        if (data.signedIn && i == math.min(1, data.youtube.length - 1))
          ..._tasteRows(data),
      ],
    ];
  }
}

// --- New ------------------------------------------------------------------------

/// New: new albums and singles, then the charts where you are.
class MusicExploreTab extends _RowsTab {
  const MusicExploreTab(
      {super.key,
      required super.tv,
      super.onUpTop,
      super.onDownEnd,
      super.firstRow});

  @override
  State<MusicExploreTab> createState() => _MusicExploreTabState();
}

class _MusicExploreTabState extends _RowsTabState<MusicExploreTab> {
  List<MusicShelf> _shelves = const [];
  bool _loading = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(refresh());
  }

  @override
  Future<void> refresh() async {
    setState(() {
      _loading = _shelves.isEmpty;
      _failed = false;
    });
    try {
      final results = await Future.wait([
        MusicCatalog.current.newReleases(),
        MusicCatalog.current.charts(),
      ]);
      if (!mounted) return;
      setState(() {
        _shelves = [...results[0], ...results[1]];
        _loading = false;
      });
    } on MusicUnavailable {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = _shelves.isEmpty;
      });
    }
  }

  @override
  Widget? emptyOrLoading(BuildContext context) {
    if (_loading) {
      return const Padding(
          padding: EdgeInsets.all(60),
          child: Center(child: CircularProgressIndicator()));
    }
    if (_failed) {
      return MusicEmpty(
          icon: Icons.cloud_off,
          text: musicUnavailableText(),
          focusNode: retryNode,
          action: tr('Retry'),
          onAction: () => unawaited(refresh()));
    }
    return null;
  }

  @override
  List<(String, Widget)> buildRows(BuildContext context) =>
      [for (final (i, s) in _shelves.indexed) shelf(s, 'new', i)];
}

/// Home's chips (owner, 2026-12-12: "the top pills should now show the
/// genre I chose", "the option to toggle the Mood option or my genre"):
/// with genres picked in Personalize, the picks in their order (My genres)
/// or the service's Moods & genres ([MusicTaste.moodChips]); without
/// picks, the moods. [max] at most.
List<MusicCollection> musicChipItems(
        MusicTaste taste, List<MusicCollection> moods, {int max = 14}) =>
    (taste.genres.isNotEmpty && !taste.moodChips ? taste.genres : moods)
        .take(max)
        .toList();

// --- Radio ------------------------------------------------------------------------

/// Radio: stations of the artists played most, a radio of any song played
/// lately, and moods & genres.
class MusicRadioTab extends _RowsTab {
  const MusicRadioTab(
      {super.key,
      required super.tv,
      super.onUpTop,
      super.onDownEnd,
      super.firstRow});

  @override
  State<MusicRadioTab> createState() => _MusicRadioTabState();
}

class _MusicRadioTabState extends _RowsTabState<MusicRadioTab> {
  List<MusicCollection> _moods = const [];

  /// "For you" (Square's Radio): the songs of the stations of the three
  /// artists played most (each one's radio, kept 3 h).
  List<({MusicStation station, List<MusicTrack> songs})> _forYou = const [];

  @override
  void initState() {
    super.initState();
    unawaited(refresh());
  }

  @override
  Future<void> refresh() async {
    final plays = MusicLibrary.instance?.plays ?? const <MusicPlay>[];
    final top = stations(plays, DateTime.now(), count: 3);
    final radios = await Future.wait(
        [for (final s in top) MusicHome.instance.radioFor(s.seed.videoId)]);
    final forYou = [
      for (final (i, s) in top.indexed)
        if (radios[i].isNotEmpty)
          (station: s, songs: radios[i].take(16).toList())
    ];
    var moods = _moods;
    try {
      moods = await MusicCatalog.current.moods();
    } on MusicUnavailable {
      // Stations and song radios still work from history.
    }
    if (!mounted) return;
    setState(() {
      _forYou = forYou;
      _moods = moods;
    });
  }

  @override
  List<(String, Widget)> buildRows(BuildContext context) {
    final plays = MusicLibrary.instance?.plays ?? const <MusicPlay>[];
    final now = DateTime.now();
    final stationList = stations(plays, now, count: 12);
    final songs = listenAgain(plays, now, count: 16);
    return [
      for (final (i, f) in _forYou.indexed)
        grid('for-you-$i',
            tr('{artist} station', {'artist': f.station.artist.name}), f.songs,
            kicker: tr('For you'), asList: true),
      if (stationList.isNotEmpty)
        stationCards('stations', stationList,
            title: tr('Your stations'), kicker: tr('Station'))
      else
        (
          'hint',
          Padding(
            key: const ValueKey('music-radio-hint'),
            padding: EdgeInsets.fromLTRB(widget.tv ? 28 : 20, 20, 20, 0),
            child: Text(
                tr('Stations of the artists you play most show here. Or pick a mood below.'),
                style: const TextStyle(color: MusicStyle.muted, fontSize: 15)),
          )
        ),
      if (songs.isNotEmpty)
        (
          'song-radios',
          MusicCardShelf(
            key: const ValueKey('music-song-radios'),
            handle: rows.row('song-radios'),
            title: tr('Song radios'),
            kicker: tr('From songs you played'),
            count: songs.length,
            tv: widget.tv,
            cardSize: widget.tv ? 170 : 150,
            card: (context, i, node, size, onFocus) => MusicCard(
              focusNode: node,
              onFocus: onFocus,
              size: size,
              icon: Icons.radio,
              image: songs[i].thumbnailAt(400),
              title: tr('{title} radio', {'title': songs[i].title}),
              subtitle: songs[i].artistLine,
              onTap: () => unawaited(MusicPlayer.instance.playSong(songs[i],
                  from: tr('{title} radio', {'title': songs[i].title}))),
            ),
          )
        ),
      if (_moods.isNotEmpty) cards('moods', tr('Moods & genres'), _moods),
    ];
  }
}

// --- Library ------------------------------------------------------------------------

/// Library: Liked songs, History, the viewer's playlists, saved albums,
/// playlists and artists.
class MusicLibraryTab extends _RowsTab {
  const MusicLibraryTab(
      {super.key,
      required super.tv,
      super.onUpTop,
      super.onDownEnd,
      super.firstRow});

  @override
  State<MusicLibraryTab> createState() => _MusicLibraryTabState();
}

class _MusicLibraryTabState extends _RowsTabState<MusicLibraryTab> {
  /// Square's chips: 0 Everything, 1 Playlists, 2 Artists, 3 Albums.
  int _filter = 0;

  /// "Search your library" (phones and computers).
  final _search = TextEditingController();
  final _searchNode = FocusNode(debugLabel: 'music-library-search');
  String _text = '';

  @override
  void initState() {
    super.initState();
    MusicLibrary.instance?.addListener(_changed);
    YtmAccounts.instance.addListener(_accountChanged);
    YtmLibrary.instance.addListener(_changed);
    if (!kAppStoreBinary) SpotifyLibraryImport.instance.addListener(_changed);
    unawaited(YtmLibrary.instance.load());
  }

  @override
  void dispose() {
    MusicLibrary.instance?.removeListener(_changed);
    YtmAccounts.instance.removeListener(_accountChanged);
    YtmLibrary.instance.removeListener(_changed);
    if (!kAppStoreBinary) {
      SpotifyLibraryImport.instance.removeListener(_changed);
    }
    _search.dispose();
    _searchNode.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// Signed in, out, or another profile: the account's library follows.
  void _accountChanged() {
    unawaited(YtmLibrary.instance.load());
    _changed();
  }

  @override
  Future<void> refresh() => YtmLibrary.instance.load(refresh: true);

  bool _matches(String name) =>
      _text.trim().isEmpty ||
      TitleSearch.fold(name).contains(TitleSearch.fold(_text.trim()));

  Future<void> _newPlaylist() async {
    final name = await askMusicName(context,
        title: tr('New playlist'), label: tr('Playlist name'));
    if (name == null || name.isEmpty) return;
    final list = await MusicLibrary.instance?.createPlaylist(name);
    if (list != null && mounted) {
      await openMusicLocal(context, MusicLocalKind.playlist,
          playlistId: list.id);
    }
  }

  @override
  List<(String, Widget)> buildRows(BuildContext context) {
    final library = MusicLibrary.instance;
    if (library == null) return const [];
    final liked = library.liked;
    final playlists = [
      for (final p in library.playlists)
        if (_matches(p.name)) p
    ];
    List<MusicCollection> saved(MusicCollectionKind kind) => [
          for (final c in library.saved)
            if (c.kind == kind && _matches(c.title)) c
        ];
    final artists = saved(MusicCollectionKind.artist);
    final everything = _filter == 0;
    // The signed-in account's own YouTube Music library (V-Musik settings).
    final signIn = YtmAccounts.instance.current;
    final yt = YtmLibrary.instance;
    final signedIn = signIn != null && !signIn.expired;
    List<MusicCollection> mine(List<MusicCollection> list) => [
          for (final c in list)
            if (_matches(c.title)) c
        ];
    final ytPlaylists = signedIn ? mine(yt.playlists) : <MusicCollection>[];
    final ytAlbums = signedIn ? mine(yt.albums) : <MusicCollection>[];
    final ytArtists = signedIn ? mine(yt.artists) : <MusicCollection>[];
    final actions =
        <({IconData icon, String title, String? sub, VoidCallback onTap})>[
      (
        icon: Icons.favorite,
        title: tr('Liked songs'),
        sub: trPlural(liked.length, '{n} song', '{n} songs'),
        onTap: () => unawaited(openMusicLocal(context, MusicLocalKind.liked))
      ),
      (
        icon: Icons.history,
        title: tr('History'),
        sub: null,
        onTap: () => unawaited(openMusicLocal(context, MusicLocalKind.history))
      ),
      (
        icon: Icons.add,
        title: tr('New playlist'),
        sub: null,
        onTap: () => unawaited(_newPlaylist())
      ),
      // Not on Apple (it plays from a V-Musik server: no account, no
      // import of its own).
      if (!kAppStoreBinary)
        (
          icon: Icons.move_down,
          title: tr('Import from Spotify'),
          sub: null,
          onTap: () => unawaited(openSpotifyImport(context))
        ),
      // V-Musik settings: sign in, the account's name once signed in.
      if (!kAppStoreBinary)
        (
          icon: Icons.account_circle,
          title: 'YouTube Music',
          sub: signIn == null
              ? tr('Sign in')
              : signIn.expired
                  ? tr('Sign in again')
                  : signIn.name,
          onTap: () => unawaited(openMusicAccount(context))
        ),
    ];
    final accent = Theme.of(context).colorScheme.primary;
    final spotify = kAppStoreBinary ? null : SpotifyLibraryImport.instance;
    return [
      // A Spotify library import running (V-Musik > Import from Spotify).
      if (spotify != null && spotify.running)
        (
          'spotify-import',
          Padding(
            key: const ValueKey('music-spotify-import'),
            padding: EdgeInsets.fromLTRB(widget.tv ? 28 : 20, 12, 20, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                    tr('Importing from Spotify: {n} of {total}',
                        {'n': '${spotify.done}', 'total': '${spotify.total}'}),
                    style: const TextStyle(
                        color: MusicStyle.muted, fontSize: 14.5)),
                const SizedBox(height: 6),
                LinearProgressIndicator(
                    value: spotify.total == 0
                        ? null
                        : (spotify.done / spotify.total).clamp(0.0, 1.0)),
              ],
            ),
          )
        ),
      (
        'chips',
        MusicChips(
          key: const ValueKey('music-library-chips'),
          handle: rows.row('chips'),
          tv: widget.tv,
          selected: _filter,
          labels: [
            tr('Everything'),
            tr('Playlists'),
            tr('Artists'),
            tr('Albums'),
          ],
          onTap: (i) => setState(() => _filter = i),
        )
      ),
      if (!widget.tv)
        (
          'search',
          Padding(
            key: const ValueKey('music-library-search'),
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
            child: TvTextFieldGate(
              focusNode: _searchNode,
              builder: (context, readOnly) => TextField(
                controller: _search,
                focusNode: _searchNode,
                readOnly: readOnly,
                onChanged: (t) => setState(() => _text = t),
                style: const TextStyle(fontSize: 17, color: Colors.white),
                decoration: InputDecoration(
                  hintText: tr('Search your library'),
                  prefixIcon: const Icon(Icons.search),
                  filled: true,
                  fillColor: Colors.white.withValues(alpha: 0.08),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(30),
                      borderSide: BorderSide.none),
                ),
              ),
            ),
          )
        ),
      if ((everything || _filter == 2) && artists.isNotEmpty)
        cards('artists', tr('Artists you follow'), artists),
      if (everything && _text.trim().isEmpty)
        (
          'mine',
          MusicCardShelf(
            key: const ValueKey('music-library-mine'),
            handle: rows.row('mine'),
            title: tr('Your music'),
            count: actions.length,
            tv: widget.tv,
            cardSize: widget.tv ? 150 : 130,
            card: (context, i, node, size, onFocus) {
              final a = actions[i];
              return SizedBox(
                width: size + 12,
                child: MusicTile(
                  focusNode: node,
                  onFocus: onFocus,
                  onTap: a.onTap,
                  padding: const EdgeInsets.all(5),
                  builder: (context, focused) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: size,
                        height: size,
                        decoration: BoxDecoration(
                          borderRadius:
                              BorderRadius.circular(MusicStyle.corner),
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              accent.withValues(alpha: i == 0 ? 0.65 : 0.25),
                              const Color(0xFF1A1A1A),
                            ],
                          ),
                        ),
                        child: Icon(a.icon,
                            size: size * 0.38, color: Colors.white),
                      ),
                      const SizedBox(height: 8),
                      Text(a.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 15.5,
                              color: Colors.white,
                              fontWeight: FontWeight.w500)),
                      if (a.sub case final s?)
                        Text(s,
                            style: const TextStyle(
                                fontSize: 13.5, color: MusicStyle.muted)),
                    ],
                  ),
                ),
              );
            },
          )
        ),
      if ((everything || _filter == 1) && ytPlaylists.isNotEmpty)
        cards(
            'yt-playlists',
            kAppStoreBinary
                ? tr('Playlists from your account')
                : tr('Your YouTube Music playlists'),
            ytPlaylists),
      if ((everything || _filter == 3) && ytAlbums.isNotEmpty)
        cards(
            'yt-albums',
            kAppStoreBinary
                ? tr('Albums from your account')
                : tr('Your YouTube Music albums'),
            ytAlbums),
      if ((everything || _filter == 2) && ytArtists.isNotEmpty)
        cards(
            'yt-artists',
            kAppStoreBinary
                ? tr('Artists you follow')
                : tr('Artists you follow on YouTube Music'),
            ytArtists),
      if ((everything || _filter == 1) && playlists.isNotEmpty)
        (
          'playlists',
          MusicCardShelf(
            key: const ValueKey('music-library-playlists'),
            handle: rows.row('playlists'),
            title: tr('Your playlists'),
            count: playlists.length,
            tv: widget.tv,
            cardSize: widget.tv ? 170 : 150,
            card: (context, i, node, size, onFocus) {
              final p = playlists[i];
              final first = library.tracksOf(p.id).firstOrNull;
              return MusicCard(
                focusNode: node,
                onFocus: onFocus,
                size: size,
                icon: Icons.queue_music,
                image: first?.thumbnailAt(400),
                title: p.name,
                subtitle: trPlural(p.songs.length, '{n} song', '{n} songs'),
                onTap: () => unawaited(openMusicLocal(
                    context, MusicLocalKind.playlist,
                    playlistId: p.id)),
              );
            },
          )
        ),
      if ((everything || _filter == 1) &&
          saved(MusicCollectionKind.playlist).isNotEmpty)
        cards('saved-playlist', tr('Saved playlists'),
            saved(MusicCollectionKind.playlist)),
      if ((everything || _filter == 3) &&
          saved(MusicCollectionKind.album).isNotEmpty)
        cards('saved-album', tr('Saved albums'),
            saved(MusicCollectionKind.album)),
    ];
  }
}

/// Phones: V-Musik's name and the account button at the top of Home (Square's
/// top row): the way to V-Musik settings (the YouTube Music account, the
/// merged bars, the sound). TV boxes and computers have the Settings tab.
class _MusicPhoneHeader extends StatelessWidget {
  const _MusicPhoneHeader({super.key});

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final signIn = YtmAccounts.instance.current;
    final photo = signIn == null || signIn.expired ? null : signIn.photo;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 14, 0),
      child: Row(children: [
        Icon(Icons.graphic_eq, color: accent, size: 26),
        const SizedBox(width: 8),
        const Text('V-Musik',
            style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w700,
                color: Colors.white,
                letterSpacing: 0.5)),
        const Spacer(),
        Tooltip(
          message: tr('V-Musik settings'),
          child: InkResponse(
            onTap: () => unawaited(openMusicSettings(context)),
            radius: 26,
            child: photo != null
                ? MusicArt(
                    url: photo, size: 40, round: true, icon: Icons.person)
                : Container(
                    width: 40,
                    height: 40,
                    decoration: const BoxDecoration(
                        color: MusicStyle.card, shape: BoxShape.circle),
                    child: const Icon(Icons.settings_outlined,
                        color: Colors.white70, size: 22),
                  ),
          ),
        ),
      ]),
    );
  }
}
