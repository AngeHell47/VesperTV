// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../l10n/l10n.dart';
import '../../utils/app_store.dart';
import '../storage_service.dart';
import 'music_home.dart';
import 'music_library.dart';
import 'music_models.dart';
import 'music_player.dart';
import 'music_search_filter.dart';
import 'music_sound.dart';
import 'ytm_account.dart';
import 'ytm_client.dart';
import 'ytm_library.dart';

/// One row of a list in the car.
@immutable
class MusicCarItem {
  const MusicCarItem(this.id, this.title,
      {this.subtitle, this.art, this.playable = false});

  final String id;
  final String title;
  final String? subtitle;
  final String? art;

  /// A song (else a list the car opens).
  final bool playable;

  Map<String, Object?> toMap() => {
        'id': id,
        'title': title,
        if (subtitle != null) 'subtitle': subtitle,
        if (art != null) 'art': art,
        'playable': playable,
      };
}

/// A car list's song id: `s|<list>|<n>|<videoId>` (the list's own id may
/// hold `|`: a playlist is `p|<id>`, a YouTube Music page `c|<browseId>`).
@immutable
class MusicCarSongId {
  const MusicCarSongId(this.list, this.index, this.videoId);

  final String list;
  final int index;
  final String videoId;

  String get id => 's|$list|$index|$videoId';

  static MusicCarSongId? parse(String id) {
    if (!id.startsWith('s|')) return null;
    final last = id.lastIndexOf('|');
    final mid = last > 2 ? id.lastIndexOf('|', last - 1) : -1;
    if (mid <= 2) return null;
    final index = int.tryParse(id.substring(mid + 1, last));
    final videoId = id.substring(last + 1);
    if (index == null || index < 0 || videoId.isEmpty) return null;
    return MusicCarSongId(id.substring(2, mid), index, videoId);
  }
}

/// V-Musik in Android Auto (owner, 2026-12-06: "do what must be done").
/// MusicService (MusicCar.kt) is a media library for the car; its questions
/// come here on `vespertv/music_car`:
/// - `children` (a list's id): the car's tabs (Quick picks, Liked songs,
///   Playlists, Recent) and each one's songs or lists;
/// - `search` (the words): songs for the car's search;
/// - `play` ({id, query}): a song picked in a list (played the way V-Musik
///   plays it there) or "play X" by voice;
/// - `resume`: Play with nothing loaded: V-Musik's last queue;
/// - `save`: V-Musik's own Dart is going (no car, the music paused): the
///   queue saved where it is, for the next time.
///
/// The app's Dart answers while the app runs; with the app closed,
/// V-Musik's own does ([musicCarMain]).
class MusicCar {
  MusicCar({
    MusicPlayer? player,
    MusicLibrary? Function()? library,
    YtmClient? ytm,
    MusicHome? home,
    Future<List<MusicCollection>> Function()? accountPlaylists,
    bool Function()? kids,
  })  : _player = player ?? MusicPlayer.instance,
        _library = library ?? (() => MusicLibrary.instance),
        _ytm = ytm ?? YtmClient.instance,
        _home = home ?? MusicHome.instance,
        _accountPlaylists = accountPlaylists ?? _signedInPlaylists,
        _kids = kids ?? (() => YtmClient.kidsProfile());

  static final instance = MusicCar();
  static const channel = MethodChannel('vespertv/music_car');

  /// The longest list sent to the car.
  static const maxRows = 100;

  /// The car's tabs.
  static const quick = 'quick', liked = 'liked', lists = 'lists';
  static const recent = 'recent', search = 'search', root = 'root';

  final MusicPlayer _player;
  final MusicLibrary? Function() _library;
  final YtmClient _ytm;
  final MusicHome _home;
  final Future<List<MusicCollection>> Function() _accountPlaylists;
  final bool Function() _kids;

  /// Each list as last sent to the car, by its id: "play" finds the song's
  /// list (and its place in it) here.
  final _lists = <String, List<MusicTrack>>{};
  final _titles = <String, String>{};

  /// Every song sent to the car lately, by id (a list gone since).
  final _known = <String, MusicTrack>{};

  /// Android's player plays (or loads) V-Musik now: Android Auto kept it
  /// going while the app was closed, or it went on behind a warm exit.
  static Future<bool> musicPlaying() async {
    try {
      final state = await const MethodChannel('vespertv/music')
          .invokeMapMethod<String, Object?>('state');
      return state?['playWhenReady'] == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Listens to the car's questions, then tells MusicService this Dart
  /// answers. First it takes over MusicService's queue when that one plays
  /// (the car started it, or the app closed): sent again, it restarted.
  static Future<void> attach() async {
    channel.setMethodCallHandler(instance._onCall);
    try {
      await MusicPlayer.instance.adoptNative();
    } catch (e) {
      debugPrint('MusicCar: queue not taken over ($e)');
    } finally {
      try {
        await channel.invokeMethod<void>('ready');
      } on MissingPluginException {
        // No Android player here (tests, computers).
      } on PlatformException catch (e) {
        debugPrint('MusicCar: ready not sent (${e.message})');
      }
    }
  }

  /// A question from MusicCar.kt, as the channel hands it over.
  @visibleForTesting
  Future<Object?> handle(MethodCall call) => _onCall(call);

  Future<Object?> _onCall(MethodCall call) async {
    switch (call.method) {
      case 'children':
        final items = await children('${call.arguments}');
        return [for (final i in items) i.toMap()];
      case 'search':
        final items = await searchSongs('${call.arguments}');
        return [for (final i in items) i.toMap()];
      case 'play':
        final args = call.arguments is Map ? call.arguments as Map : const {};
        return play(id: args['id'] as String?, query: args['query'] as String?);
      case 'resume':
        return resume();
      case 'save':
        await _player.saveNow();
        return null;
    }
    return null;
  }

  // --- Lists -----------------------------------------------------------------

  /// [parentId]'s rows: the tabs, a tab's songs or lists, a list's songs.
  Future<List<MusicCarItem>> children(String parentId) async {
    try {
      switch (parentId) {
        case root:
          return [
            MusicCarItem(quick, tr('Quick picks')),
            MusicCarItem(liked, tr('Liked songs')),
            MusicCarItem(lists, tr('Playlists')),
            MusicCarItem(recent, tr('Recent')),
          ];
        case quick:
          return _songs(quick, tr('Quick picks'), await _quickPicks());
        case liked:
          return _songs(liked, tr('Liked songs'),
              _library()?.liked ?? const <MusicTrack>[]);
        case recent:
          return _songs(recent, tr('Recent'), _recent());
        case lists:
          return await _playlists();
      }
      if (parentId.startsWith('p|')) {
        final id = parentId.substring(2);
        final lib = _library();
        return _songs(parentId, lib?.playlist(id)?.name ?? '',
            lib?.tracksOf(id) ?? const <MusicTrack>[]);
      }
      if (parentId.startsWith('c|')) {
        final page = await _ytm.page(parentId.substring(2));
        return _songs(parentId, page.title, page.tracks, art: page.thumbnail);
      }
    } on MusicUnavailable {
      debugPrint('MusicCar: no answer for $parentId');
    }
    return const [];
  }

  /// Songs for the car's search (the top song first).
  Future<List<MusicCarItem>> searchSongs(String words) async {
    final query = words.trim();
    if (query.isEmpty) return const [];
    try {
      final found = await _ytm.search(query);
      final top = found.top;
      final seen = <String>{};
      final songs = [
        if (top is MusicTrack) top,
        ...found.topTracks,
        ...found.songs,
      ].where((t) => seen.add(t.videoId)).toList();
      return _songs(search, query, songs);
    } on MusicUnavailable {
      return const [];
    }
  }

  List<MusicCarItem> _songs(String listId, String title, List<MusicTrack> songs,
      {String? art}) {
    final shown = (_kids() ? MusicKids.items(songs) : songs)
        .take(maxRows)
        .toList(growable: false);
    _lists[listId] = shown;
    _titles[listId] = title;
    if (_known.length > 2000) _known.clear();
    final rows = <MusicCarItem>[];
    for (var i = 0; i < shown.length; i++) {
      final song = shown[i];
      _known[song.videoId] = song;
      rows.add(MusicCarItem(
        MusicCarSongId(listId, i, song.videoId).id,
        song.title,
        subtitle: song.artistLine.isEmpty ? null : song.artistLine,
        art: song.thumbnailAt(300) ?? art,
        playable: true,
      ));
    }
    return rows;
  }

  /// Home's Quick picks; signed in, the account's own Home's first row of
  /// songs; with nothing played yet, YouTube Music's new and popular songs.
  /// The car waits for Personalize's songs (no screen to show first): a new
  /// listener's Quick picks are made from them.
  Future<List<MusicTrack>> _quickPicks() async {
    final data = await _home.load(waitForPicks: true);
    if (data.quickPicks.isNotEmpty) return data.quickPicks;
    for (final shelf in data.youtube) {
      final songs = shelf.tracks.toList();
      if (songs.length >= 5) return songs;
    }
    return data.listenAgain;
  }

  /// What was played, newest first, each song once.
  List<MusicTrack> _recent() {
    final seen = <String>{};
    return [
      for (final p in _library()?.plays ?? const <MusicPlay>[])
        if (seen.add(p.track.videoId)) p.track
    ];
  }

  /// V-Musik's playlists, the saved albums / playlists, then a signed-in
  /// account's own playlists.
  Future<List<MusicCarItem>> _playlists() async {
    final lib = _library();
    final out = <MusicCarItem>[];
    final ids = <String>{};
    void add(MusicCarItem item) {
      if (out.length < maxRows && ids.add(item.id)) out.add(item);
    }

    for (final list in lib?.playlists ?? const <MusicPlaylist>[]) {
      final songs = lib!.tracksOf(list.id);
      add(MusicCarItem('p|${list.id}', list.name,
          subtitle: tr('{n} songs', {'n': songs.length}),
          art: songs.firstOrNull?.thumbnailAt(300)));
    }
    final saved = [
      ...?lib?.saved,
      ...await _accountPlaylists(),
    ];
    for (final c in saved) {
      if (c.kind != MusicCollectionKind.album &&
          c.kind != MusicCollectionKind.playlist) {
        continue;
      }
      add(MusicCarItem('c|${c.id}', c.title,
          subtitle: c.subtitle, art: c.thumbnail));
    }
    return out;
  }

  static Future<List<MusicCollection>> _signedInPlaylists() async {
    if (YtmAccounts.instance.active == null) return const [];
    try {
      await YtmLibrary.instance.load();
    } catch (e) {
      debugPrint('MusicCar: account playlists not read ($e)');
    }
    return YtmLibrary.instance.playlists;
  }

  // --- Playing ---------------------------------------------------------------

  /// A song picked in a car list ([id]) or "play X" by voice ([query]).
  /// False when nothing could play.
  Future<bool> play({String? id, String? query}) async {
    final song = id == null ? null : MusicCarSongId.parse(id);
    if (song != null) return _playListed(song);
    final words = query?.trim() ?? '';
    if (words.isEmpty) return resume();
    return _playSearch(words);
  }

  /// As V-Musik plays it there: a Quick pick or a search result = the song
  /// and its radio; a list = that list from the song.
  Future<bool> _playListed(MusicCarSongId picked) async {
    var list = _lists[picked.list];
    // Another Dart listed it (the app opened or closed since): listed again.
    if (list == null && picked.list != search) {
      await children(picked.list);
      list = _lists[picked.list];
    }
    var at = -1;
    if (list != null) {
      at = picked.index < list.length &&
              list[picked.index].videoId == picked.videoId
          ? picked.index
          : list.indexWhere((t) => t.videoId == picked.videoId);
    }
    if (list == null || at < 0) {
      final known = _known[picked.videoId];
      if (known != null) {
        await _player.playSong(known);
        return true;
      }
      return _playRadioOf(picked.videoId);
    }
    if (picked.list == quick || picked.list == search) {
      await _player.playSong(list[at]);
    } else {
      await _player.playList(list, start: at, from: _titles[picked.list]);
    }
    return true;
  }

  /// A song known only by its id: its YouTube Music radio (the song first).
  Future<bool> _playRadioOf(String videoId) async {
    try {
      final radio = await _ytm.radio(videoId);
      if (radio.tracks.isEmpty) return false;
      await _player.playList(radio.tracks, from: tr('Radio'));
      return true;
    } on MusicUnavailable {
      return false;
    }
  }

  /// "Play X": YouTube Music's top result (a song with its radio, an album
  /// or playlist, an artist's mix), else its first song.
  Future<bool> _playSearch(String words) async {
    final MusicSearchResults found;
    try {
      found = await _ytm.search(words);
    } on MusicUnavailable {
      return false;
    }
    final top = found.top;
    if (top is MusicTrack) {
      await _player.playSong(top);
      return true;
    }
    if (top is MusicCollection) {
      try {
        switch (top.kind) {
          case MusicCollectionKind.album:
          case MusicCollectionKind.playlist:
            final page = await _ytm.page(top.id);
            final songs = _kids() ? MusicKids.items(page.tracks) : page.tracks;
            if (songs.isNotEmpty) {
              await _player.playList(songs, from: page.title);
              return true;
            }
          case MusicCollectionKind.artist:
            final page = await _ytm.page(top.id);
            final radio = page.radio;
            if (radio != null) {
              await _player.playRadio(radio,
                  from: tr('{name} mix', {'name': page.title}));
              return true;
            }
          case MusicCollectionKind.mood:
            break;
        }
      } on MusicUnavailable {
        // Its songs below.
      }
    }
    final song = found.topTracks.firstOrNull ?? found.songs.firstOrNull;
    if (song == null) return false;
    await _player.playSong(song);
    return true;
  }

  /// Play with nothing loaded: V-Musik's last queue, else the first Quick
  /// pick and its radio.
  Future<bool> resume() async {
    _player.restore();
    if (_player.active) {
      await _player.play();
      return true;
    }
    final picks = await _quickPicks();
    if (picks.isEmpty) return false;
    await _player.playSong(picks.first);
    return true;
  }

  @visibleForTesting
  List<MusicTrack>? debugList(String id) => _lists[id];
}

/// V-Musik's own Dart (MusicBrain in MusicCar.kt): the app is closed and a
/// car browses V-Musik. Only what the music needs: settings, language, the
/// library, the YouTube Music sign-in, the player.
///
/// Lives in this file, which main.dart imports: a release build leaves out
/// a library the app doesn't import, and the engine then can't find this.
@pragma('vm:entry-point')
void musicCarMain() {
  // Android Auto only. Kept as an entry point, so said here for App Store
  // builds to drop what it reaches.
  if (kAppStoreBinary) return;
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();
    DartPluginRegistrant.ensureInitialized();
    final storage = StorageService();
    await storage.init(migrate: false);
    await L10n.apply(storage.getLanguage());
    MusicLibrary.instance = MusicLibrary(storage);
    wireYouTubeMusicAccount(storage.getActiveViewerId);
    // Kids profiles: YouTube's Restricted Mode, no music videos (as the app).
    YtmClient.kidsProfile = () => storage
        .getViewerProfiles()
        .any((p) => p.id == storage.getActiveViewerId() && p.isRestricted);
    MusicPlayer.storageHook = storage;
    MusicSound.instance.load();
    // The account's own Home and playlists in the car's lists.
    await YtmAccounts.instance.load();
    await MusicCar.attach();
    debugPrint('MusicCar: V-Musik answers the car (its own Dart, the app '
        'closed)');
  }, (e, stack) => debugPrint('MusicCar: own Dart failed: $e\n$stack'));
}
