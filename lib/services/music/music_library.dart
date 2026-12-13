// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../storage_service.dart';
import 'music_models.dart';
import 'music_taste.dart';

/// A playlist the viewer made in V-Musik (or imported: [source]).
@immutable
class MusicPlaylist {
  const MusicPlaylist({
    required this.id,
    required this.name,
    this.songs = const [],
    this.source,
    this.updated,
  });

  final String id;
  final String name;

  /// Video ids, in order.
  final List<String> songs;

  /// Where it was imported from (a Spotify link), when it was.
  final String? source;
  final DateTime? updated;

  MusicPlaylist copyWith({String? name, List<String>? songs}) => MusicPlaylist(
      id: id,
      name: name ?? this.name,
      songs: songs ?? this.songs,
      source: source,
      updated: DateTime.now());

  Map<String, Object?> toJson() => {
        'id': id,
        'n': name,
        's': songs,
        if (source != null) 'src': source,
        if (updated != null) 'u': updated!.millisecondsSinceEpoch ~/ 1000,
      };

  static MusicPlaylist? fromJson(Object? json) {
    if (json is! Map || json['id'] is! String) return null;
    final u = json['u'];
    return MusicPlaylist(
      id: json['id'] as String,
      name: '${json['n'] ?? ''}',
      songs: [
        for (final s in (json['s'] as List?) ?? const [])
          if (s is String) s
      ],
      source: json['src'] as String?,
      updated: u is int ? DateTime.fromMillisecondsSinceEpoch(u * 1000) : null,
    );
  }
}

/// One play: the song and when it counted (30 s in, or half of it).
typedef MusicPlay = ({MusicTrack track, DateTime at});

/// V-Musik's library, per profile: liked songs, the viewer's playlists,
/// saved albums / playlists / artists (synced like favourites), and what
/// was played (device-only: [StorageService]'s music history).
///
/// Read from storage on use (cached by the stored text), so a sync that
/// changed it, or a profile switch, shows at once.
class MusicLibrary extends ChangeNotifier {
  MusicLibrary(this._storage, {DateTime Function()? now})
      : _now = now ?? DateTime.now;

  final StorageService _storage;
  final DateTime Function() _now;

  /// Set by the app root once storage is ready.
  static MusicLibrary? instance;

  /// Plays kept (~ months of listening); songs no play, like or playlist
  /// uses any more are dropped from the saved details.
  static const maxPlays = 1500;

  String? _libraryRaw, _historyRaw;
  _Library _library = _Library.empty();
  _History _history = _History.empty();

  _Library get _lib {
    final raw = _storage.getMusicLibrary();
    if (!identical(raw, _libraryRaw) && raw != _libraryRaw) {
      _libraryRaw = raw;
      _library = _Library.parse(raw);
    }
    return _library;
  }

  _History get _hist {
    final raw = _storage.getMusicHistory();
    if (!identical(raw, _historyRaw) && raw != _historyRaw) {
      _historyRaw = raw;
      _history = _History.parse(raw);
    }
    return _history;
  }

  Future<void> _saveLibrary(_Library lib) async {
    final raw = jsonEncode(lib.toJson());
    _libraryRaw = raw;
    _library = lib;
    await _storage.setMusicLibrary(raw);
    notifyListeners();
  }

  Future<void> _saveHistory(_History h) async {
    final raw = jsonEncode(h.toJson());
    _historyRaw = raw;
    _history = h;
    await _storage.setMusicHistory(raw);
    notifyListeners();
  }

  // --- Liked songs ---------------------------------------------------------

  bool isLiked(String videoId) => _lib.liked.contains(videoId);

  /// Newest first.
  List<MusicTrack> get liked => [
        for (final id in _lib.liked)
          if (_lib.songs[id] case final t?) t
      ];

  Future<void> setLiked(MusicTrack track, bool liked) async {
    final lib = _lib.copy();
    lib.liked.remove(track.videoId);
    if (liked) {
      lib.liked.insert(0, track.videoId);
      lib.songs[track.videoId] = track;
    }
    lib.prune();
    await _saveLibrary(lib);
    onLiked?.call(track, liked);
  }

  /// Set by the app root: a song liked or un-liked here, so a signed-in
  /// profile's YouTube Music account likes it too (`ytm_library.dart`).
  static void Function(MusicTrack track, bool liked)? onLiked;

  // --- Playlists -----------------------------------------------------------

  List<MusicPlaylist> get playlists => List.unmodifiable(_lib.playlists);

  MusicPlaylist? playlist(String id) =>
      _lib.playlists.where((p) => p.id == id).firstOrNull;

  List<MusicTrack> tracksOf(String playlistId) => [
        for (final id in playlist(playlistId)?.songs ?? const <String>[])
          if (_lib.songs[id] case final t?) t
      ];

  Future<MusicPlaylist> createPlaylist(String name,
      {List<MusicTrack> songs = const [], String? source}) async {
    final lib = _lib.copy();
    final id = 'p${_now().microsecondsSinceEpoch.toRadixString(36)}';
    final seen = <String>{};
    final list = MusicPlaylist(
        id: id,
        name: name.trim().isEmpty ? 'Playlist' : name.trim(),
        songs: [
          for (final s in songs)
            if (seen.add(s.videoId)) s.videoId
        ],
        source: source,
        updated: _now());
    for (final s in songs) {
      lib.songs[s.videoId] = s;
    }
    lib.playlists.insert(0, list);
    await _saveLibrary(lib);
    return list;
  }

  Future<void> renamePlaylist(String id, String name) => _editPlaylist(
      id, (p) => p.copyWith(name: name.trim().isEmpty ? p.name : name.trim()));

  Future<void> deletePlaylist(String id) async {
    final lib = _lib.copy();
    lib.playlists.removeWhere((p) => p.id == id);
    lib.prune();
    await _saveLibrary(lib);
  }

  /// Adds songs at the end (each once).
  Future<void> addToPlaylist(String id, List<MusicTrack> songs) async {
    final lib = _lib.copy();
    final i = lib.playlists.indexWhere((p) => p.id == id);
    if (i < 0) return;
    final ids = List.of(lib.playlists[i].songs);
    for (final s in songs) {
      lib.songs[s.videoId] = s;
      if (!ids.contains(s.videoId)) ids.add(s.videoId);
    }
    lib.playlists[i] = lib.playlists[i].copyWith(songs: ids);
    await _saveLibrary(lib);
  }

  Future<void> removeFromPlaylist(String id, String videoId) => _editPlaylist(
      id, (p) => p.copyWith(songs: [...p.songs.where((s) => s != videoId)]));

  Future<void> moveInPlaylist(String id, int from, int to) =>
      _editPlaylist(id, (p) {
        if (from < 0 || from >= p.songs.length) return p;
        final songs = List.of(p.songs);
        final song = songs.removeAt(from);
        songs.insert(to.clamp(0, songs.length), song);
        return p.copyWith(songs: songs);
      });

  Future<void> _editPlaylist(
      String id, MusicPlaylist Function(MusicPlaylist) edit) async {
    final lib = _lib.copy();
    final i = lib.playlists.indexWhere((p) => p.id == id);
    if (i < 0) return;
    lib.playlists[i] = edit(lib.playlists[i]);
    lib.prune();
    await _saveLibrary(lib);
  }

  /// What an earlier Spotify library import made ([importLibrary]).
  static const spotifyExportSource = 'spotify:export';

  /// Spotify's library import (`spotify_library_import.dart`): everything in
  /// one save (thousands of songs one by one rewrote the whole library each
  /// time) and without [onLiked] (the import adds them to the YouTube Music
  /// account itself, only when the viewer asks). The Liked Songs go on top in
  /// their order; a playlist an earlier import made under the same name is
  /// replaced, not doubled; saved albums / artists are added once.
  Future<({int liked, int playlists, int saved})> importLibrary({
    List<MusicTrack> liked = const [],
    List<({String name, List<MusicTrack> songs})> playlists = const [],
    List<MusicCollection> saved = const [],
  }) async {
    final lib = _lib.copy();
    final had = lib.liked.toSet();
    final added = <String>[];
    for (final t in liked) {
      lib.songs[t.videoId] = t;
      if (had.add(t.videoId)) added.add(t.videoId);
    }
    lib.liked.insertAll(0, added);
    var made = 0;
    final base = _now().microsecondsSinceEpoch;
    // Two Spotify playlists may share a name: "Mix (2)" keeps both, numbered
    // in the file's order (the same file imported again names them alike).
    final taken = <String>{};
    final names = <String>[];
    for (final p in playlists) {
      final plain = p.name.trim().isEmpty ? 'Spotify' : p.name.trim();
      var name = plain;
      for (var n = 2; !taken.add(name); n++) {
        name = '$plain ($n)';
      }
      names.add(name);
    }
    // Last first: each goes on top, so the file's first ends up first.
    for (var i = playlists.length - 1; i >= 0; i--) {
      final p = playlists[i];
      final ids = <String>[];
      final seen = <String>{};
      for (final song in p.songs) {
        lib.songs[song.videoId] = song;
        if (seen.add(song.videoId)) ids.add(song.videoId);
      }
      if (ids.isEmpty) continue;
      final name = names[i];
      final old = lib.playlists
          .indexWhere((x) => x.source == spotifyExportSource && x.name == name);
      if (old >= 0) {
        lib.playlists[old] = lib.playlists[old].copyWith(songs: ids);
      } else {
        lib.playlists.insert(
            0,
            MusicPlaylist(
                id: 'p${(base + i).toRadixString(36)}',
                name: name,
                songs: ids,
                source: spotifyExportSource,
                updated: _now()));
      }
      made++;
    }
    var savedAdded = 0;
    final savedIds = {for (final c in lib.saved) c.id};
    for (final c in saved.reversed) {
      if (!savedIds.add(c.id)) continue;
      lib.saved.insert(0, c);
      savedAdded++;
    }
    lib.prune();
    await _saveLibrary(lib);
    return (liked: added.length, playlists: made, saved: savedAdded);
  }

  // --- Saved albums, playlists, artists --------------------------------------

  bool isSaved(String id) => _lib.saved.any((c) => c.id == id);

  /// Newest first.
  List<MusicCollection> get saved => List.unmodifiable(_lib.saved);

  Future<void> setSaved(MusicCollection item, bool saved) async {
    final lib = _lib.copy();
    lib.saved.removeWhere((c) => c.id == item.id);
    if (saved) lib.saved.insert(0, item);
    await _saveLibrary(lib);
  }

  /// Many at once in one save (an AI app filling the library from a backup,
  /// the music tool): [saved] = the new ones go on top in this order, ones
  /// already saved keep their place; false = each one taken out. How many
  /// changed.
  Future<int> setSavedMany(Iterable<MusicCollection> items, bool saved) async {
    final lib = _lib.copy();
    final int changed;
    if (saved) {
      final have = {for (final c in lib.saved) c.id};
      final add = [
        for (final c in items)
          if (have.add(c.id)) c
      ];
      lib.saved.insertAll(0, add);
      changed = add.length;
    } else {
      final drop = {for (final c in items) c.id};
      final before = lib.saved.length;
      lib.saved.removeWhere((c) => drop.contains(c.id));
      changed = before - lib.saved.length;
    }
    if (changed > 0) await _saveLibrary(lib);
    return changed;
  }

  // --- Personalize ------------------------------------------------------------

  /// What this profile picked in V-Musik settings > Personalize (genres,
  /// artists, countries): saved with the library, so it syncs with it.
  MusicTaste get taste => _lib.taste;

  /// Saves new picks (a Home prompt put away stays put away).
  Future<void> setTaste(MusicTaste taste) async {
    final lib = _lib.copy()
      ..taste = taste.copyWith(at: _now(), dismissed: _lib.taste.dismissed);
    await _saveLibrary(lib);
  }

  /// Personalize > Reset: no picks; Home offers "Make V-Musik yours" again.
  Future<void> resetTaste() async {
    final lib = _lib.copy()..taste = MusicTaste.empty;
    await _saveLibrary(lib);
  }

  /// Home's "Make V-Musik yours" > Not now.
  Future<void> dismissTastePrompt() async {
    final lib = _lib.copy()..taste = _lib.taste.copyWith(dismissed: true);
    await _saveLibrary(lib);
  }

  /// Home's chips: the service's Moods & genres ([on]) or My genres.
  Future<void> setMoodChips(bool on) async {
    if (_lib.taste.moodChips == on) return;
    final lib = _lib.copy()..taste = _lib.taste.copyWith(moodChips: on);
    await _saveLibrary(lib);
  }

  // --- What was played -------------------------------------------------------

  /// Newest first.
  List<MusicPlay> get plays {
    final h = _hist;
    return [
      for (final p in h.plays.reversed)
        if (h.songs[p.id] case final t?) (track: t, at: p.at)
    ];
  }

  /// A song counted as played (MusicPlayer: 30 s in, or half of it).
  Future<void> notePlay(MusicTrack track) async {
    final h = _hist.copy();
    h.plays.add((id: track.videoId, at: _now()));
    h.songs[track.videoId] = track;
    if (h.plays.length > maxPlays) {
      h.plays.removeRange(0, h.plays.length - maxPlays);
    }
    h.prune();
    await _saveHistory(h);
  }

  /// Plays from Spotify's listening history, when they happened: the Quick
  /// picks start from it ([recentWeights] weighs them by how recent).
  Future<void> importPlays(
      List<({MusicTrack track, DateTime at})> plays) async {
    if (plays.isEmpty) return;
    final h = _hist.copy();
    for (final p in plays) {
      h.plays.add((id: p.track.videoId, at: p.at.toLocal()));
      h.songs[p.track.videoId] = p.track;
    }
    // Oldest first, as notePlay adds them.
    h.plays.sort((a, b) => a.at.compareTo(b.at));
    if (h.plays.length > maxPlays) {
      h.plays.removeRange(0, h.plays.length - maxPlays);
    }
    h.prune();
    await _saveHistory(h);
  }

  /// History > hold > Remove from history: every play of that song.
  Future<void> forgetPlays(String videoId) async {
    final h = _hist.copy();
    h.plays.removeWhere((p) => p.id == videoId);
    h.prune();
    await _saveHistory(h);
  }

  Future<void> clearHistory() async {
    _historyRaw = null;
    _history = _History.empty();
    await _storage.setMusicHistory(null);
    notifyListeners();
  }

  /// Any song the library knows (played, liked, in a playlist).
  MusicTrack? song(String videoId) =>
      _lib.songs[videoId] ?? _hist.songs[videoId];
}

class _Library {
  _Library(this.liked, this.playlists, this.saved, this.songs,
      [this.taste = MusicTaste.empty]);

  _Library.empty() : this([], [], [], {});

  final List<String> liked;
  final List<MusicPlaylist> playlists;
  final List<MusicCollection> saved;
  final Map<String, MusicTrack> songs;

  /// Personalize's picks. An older build saving the library leaves them
  /// out (an unknown field): they come back with the next Personalize.
  MusicTaste taste;

  _Library copy() => _Library(List.of(liked), List.of(playlists),
      List.of(saved), Map.of(songs), taste);

  /// Songs nothing uses any more.
  void prune() {
    final used = {...liked, for (final p in playlists) ...p.songs};
    songs.removeWhere((id, _) => !used.contains(id));
  }

  static _Library parse(String? raw) {
    if (raw == null || raw.isEmpty) return _Library.empty();
    try {
      final json = jsonDecode(raw);
      if (json is! Map) return _Library.empty();
      return _Library(
        [
          for (final id in (json['liked'] as List?) ?? const [])
            if (id is String) id
        ],
        [
          for (final p in (json['playlists'] as List?) ?? const [])
            if (MusicPlaylist.fromJson(p) case final list?) list
        ],
        [
          for (final c in (json['saved'] as List?) ?? const [])
            if (_collectionFromJson(c) case final item?) item
        ],
        {
          for (final t in (json['songs'] as List?) ?? const [])
            if (MusicTrack.fromJson(t) case final track?) track.videoId: track
        },
        MusicTaste.fromJson(json['taste']),
      );
    } catch (_) {
      return _Library.empty();
    }
  }

  Map<String, Object?> toJson() => {
        'liked': liked,
        'playlists': [for (final p in playlists) p.toJson()],
        'saved': [for (final c in saved) _collectionToJson(c)],
        'songs': [for (final t in songs.values) t.toJson()],
        if (!taste.isEmpty || taste.dismissed) 'taste': taste.toJson(),
      };
}

class _History {
  _History(this.plays, this.songs);

  _History.empty() : this([], {});

  final List<({String id, DateTime at})> plays;
  final Map<String, MusicTrack> songs;

  _History copy() => _History(List.of(plays), Map.of(songs));

  void prune() {
    final used = {for (final p in plays) p.id};
    songs.removeWhere((id, _) => !used.contains(id));
  }

  static _History parse(String? raw) {
    if (raw == null || raw.isEmpty) return _History.empty();
    try {
      final json = jsonDecode(raw);
      if (json is! Map) return _History.empty();
      return _History(
        [
          for (final p in (json['plays'] as List?) ?? const [])
            if (p is List && p.length == 2 && p[0] is String && p[1] is int)
              (
                id: p[0] as String,
                at: DateTime.fromMillisecondsSinceEpoch((p[1] as int) * 1000)
              )
        ],
        {
          for (final t in (json['songs'] as List?) ?? const [])
            if (MusicTrack.fromJson(t) case final track?) track.videoId: track
        },
      );
    } catch (_) {
      return _History.empty();
    }
  }

  Map<String, Object?> toJson() => {
        'plays': [
          for (final p in plays) [p.id, p.at.millisecondsSinceEpoch ~/ 1000]
        ],
        'songs': [for (final t in songs.values) t.toJson()],
      };
}

Map<String, Object?> _collectionToJson(MusicCollection c) => {
      'id': c.id,
      'k': c.kind.name,
      't': c.title,
      if (c.subtitle != null) 's': c.subtitle,
      if (c.thumbnail != null) 'th': c.thumbnail,
      if (c.params != null) 'p': c.params,
    };

MusicCollection? _collectionFromJson(Object? json) {
  if (json is! Map || json['id'] is! String) return null;
  final kind =
      MusicCollectionKind.values.where((k) => k.name == json['k']).firstOrNull;
  if (kind == null) return null;
  return MusicCollection(
    id: json['id'] as String,
    kind: kind,
    title: '${json['t'] ?? ''}',
    subtitle: json['s'] as String?,
    thumbnail: json['th'] as String?,
    params: json['p'] as String?,
  );
}

/// Play counts weighted by how recent they are (a play two weeks ago counts
/// half): what the viewer listens to now, for the quick picks.
Map<String, double> recentWeights(List<MusicPlay> plays, DateTime now,
    {Duration halfLife = const Duration(days: 14)}) {
  final out = <String, double>{};
  for (final p in plays) {
    final age = now.difference(p.at).inMinutes / halfLife.inMinutes;
    out[p.track.videoId] =
        (out[p.track.videoId] ?? 0) + math.pow(0.5, math.max(0, age));
  }
  return out;
}
