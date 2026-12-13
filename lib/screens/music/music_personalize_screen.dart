// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../l10n/l10n.dart';
import '../../services/app_preferences.dart';
import '../../services/music/music_catalog.dart';
import '../../services/music/music_library.dart';
import '../../services/music/music_models.dart';
import '../../services/music/music_taste.dart';
import '../../widgets/tv_text_field_gate.dart';
import 'music_screen.dart' show MusicHoldKeys;
import 'music_widgets.dart';

/// Opens V-Musik settings > Personalize. True when picks were saved.
Future<bool?> openMusicPersonalize(BuildContext context) =>
    Navigator.of(context).push<bool>(MaterialPageRoute(
        builder: (_) => const MusicPersonalizeScreen(),
        settings: const RouteSettings(name: 'music-personalize')));

/// "Make V-Musik yours" (owner, 2026-12-12): genres, then countries
/// (optional: their charts, and their top artists in the next step), then
/// artists suggested from both, or found by name. What is picked is saved
/// when the page is left ([MusicLibrary.setTaste]); Home builds rows from
/// it while the profile has little listening of its own.
///
/// Countries come before artists (Julius' order had them last) because a
/// country's top artists are the best suggestions there are for it. The
/// service offers no languages to pick: its genres cover them (K-Pop,
/// Francophone, Latin, Arabic, Bollywood...), and a country's charts too.
///
/// TV: each step is a grid the remote walks (Left / Right along a row, Up /
/// Down a column, Down past the last row = the buttons); hold Down 2 s = the
/// buttons, hold Up 2 s = the top ([MusicHoldKeys]). Phones: tap the tiles.
class MusicPersonalizeScreen extends StatefulWidget {
  const MusicPersonalizeScreen({super.key, this.suggest, this.library});

  /// Tests: the suggestions' music, the library.
  final MusicTasteSuggest? suggest;
  final MusicLibrary? library;

  @override
  State<MusicPersonalizeScreen> createState() => _MusicPersonalizeState();
}

enum _Step { genres, countries, artists }

class _MusicPersonalizeState extends State<MusicPersonalizeScreen> {
  late final MusicTasteSuggest _suggest = widget.suggest ?? MusicTasteSuggest();
  MusicLibrary? get _library => widget.library ?? MusicLibrary.instance;

  late MusicTaste _taste = _library?.taste ?? MusicTaste.empty;
  late final String _savedSig = _taste.signature;
  bool _saved = false;

  _Step _step = _Step.genres;

  List<MusicCollection>? _genres;
  bool _genresFailed = false;

  /// The artists step's tiles, in a fixed order while it is open (picking
  /// one adds its related artists right after it, never before: the tile
  /// with focus stays where it is).
  List<MusicCollection> _artists = const [];
  bool _artistsLoading = false;
  final _related = <String>{};

  /// A search's artists, in place of the suggestions while there is one.
  List<MusicCollection>? _found;
  String _query = '';
  bool _searching = false;

  final _grid = _GridFocus();
  final _field = FocusNode(debugLabel: 'personalize-search');
  final _text = TextEditingController();
  final _buttons = [
    FocusNode(debugLabel: 'personalize-reset'),
    FocusNode(debugLabel: 'personalize-back'),
    FocusNode(debugLabel: 'personalize-next'),
  ];
  late final _holds = MusicHoldKeys(
    onDown: () {
      _buttons[2].requestFocus();
      return true;
    },
    onUp: () {
      _focusTop();
      return true;
    },
    active: () => mounted && (ModalRoute.of(context)?.isCurrent ?? false),
  );

  @override
  void initState() {
    super.initState();
    _holds.attach();
    unawaited(_loadGenres());
  }

  @override
  void dispose() {
    _holds.detach();
    _grid.dispose();
    _field.dispose();
    _text.dispose();
    for (final b in _buttons) {
      b.dispose();
    }
    super.dispose();
  }

  bool get _tv => context.read<AppPreferences?>()?.isTelevision ?? false;

  Future<void> _loadGenres() async {
    setState(() => _genresFailed = false);
    try {
      final genres = await _suggest.genres();
      if (!mounted) return;
      setState(() => _genres = genres);
      _focusGridSoon();
    } on MusicUnavailable {
      if (mounted) setState(() => _genresFailed = true);
    }
  }

  Future<void> _loadArtists() async {
    setState(() {
      _artistsLoading = true;
      _artists = [..._taste.artists];
    });
    List<MusicCollection> more = const [];
    try {
      more = await _suggest.artistsFor(_taste);
    } on MusicUnavailable {
      // The picked ones and the search stay.
    }
    if (!mounted || _step != _Step.artists) return;
    setState(() {
      final have = {for (final a in _artists) a.id};
      _artists = [
        ..._artists,
        for (final a in more)
          if (have.add(a.id)) a
      ];
      _artistsLoading = false;
    });
    _focusGridSoon();
  }

  Future<void> _search(String query) async {
    final q = query.trim();
    setState(() {
      _query = q;
      _found = q.isEmpty ? null : _found;
      _searching = q.isNotEmpty;
    });
    if (q.isEmpty) return;
    List<MusicCollection> found = const [];
    try {
      found = await _suggest.search(q);
    } on MusicUnavailable {
      // Nothing found, said below.
    }
    if (!mounted || q != _query) return;
    setState(() {
      _found = found;
      _searching = false;
    });
    if (found.isNotEmpty) _focusGridSoon();
  }

  void _clearSearch() {
    _text.clear();
    setState(() {
      _query = '';
      _found = null;
      _searching = false;
    });
  }

  // --- Picking -------------------------------------------------------------------

  void _toggleGenre(MusicCollection g) {
    final on = _taste.genres.any((x) => _sameGenre(x, g));
    if (!on && _taste.genres.length >= MusicTaste.maxGenres) return;
    setState(() => _taste = _taste.copyWith(
        genres: on
            ? [..._taste.genres.where((x) => !_sameGenre(x, g))]
            : [..._taste.genres, g]));
  }

  static bool _sameGenre(MusicCollection a, MusicCollection b) =>
      a.id == b.id && a.params == b.params;

  void _toggleCountry(String code) {
    final on = _taste.countries.contains(code);
    if (!on && _taste.countries.length >= MusicTaste.maxCountries) return;
    setState(() => _taste = _taste.copyWith(
        countries: on
            ? [..._taste.countries.where((c) => c != code)]
            : [..._taste.countries, code]));
  }

  void _toggleArtist(MusicCollection a, {required int at}) {
    final on = _taste.artists.any((x) => x.id == a.id);
    if (!on && _taste.artists.length >= MusicTaste.maxArtists) return;
    setState(() => _taste = _taste.copyWith(
        artists: on
            ? [..._taste.artists.where((x) => x.id != a.id)]
            : [..._taste.artists, a]));
    if (!on && _found == null && _related.add(a.id)) {
      unawaited(_addRelated(a, at));
    }
  }

  /// Artists like the one just picked, right after its tile.
  Future<void> _addRelated(MusicCollection a, int at) async {
    final related = await _suggest.relatedTo(a.id);
    if (!mounted || related.isEmpty || _found != null) return;
    setState(() {
      final have = {for (final x in _artists) x.id};
      final add = [
        for (final r in related)
          if (have.add(r.id)) r
      ].take(6);
      final i = _artists.indexWhere((x) => x.id == a.id);
      final list = [..._artists]..insertAll(i < 0 ? at + 1 : i + 1, add);
      _artists = list;
    });
  }

  // --- Steps -----------------------------------------------------------------------

  void _go(_Step step) {
    _clearSearch();
    setState(() => _step = step);
    _grid.reset();
    if (step == _Step.artists) unawaited(_loadArtists());
    _focusGridSoon(force: true);
  }

  void _next() {
    switch (_step) {
      case _Step.genres:
        _go(_Step.countries);
      case _Step.countries:
        _go(_Step.artists);
      case _Step.artists:
        unawaited(_finish());
    }
  }

  void _back() {
    switch (_step) {
      case _Step.genres:
        Navigator.of(context).maybePop();
      case _Step.countries:
        _go(_Step.genres);
      case _Step.artists:
        _go(_Step.countries);
    }
  }

  Future<void> _save() async {
    if (_saved || _taste.signature == _savedSig) return;
    _saved = true;
    await _library?.setTaste(_taste);
  }

  Future<void> _finish() async {
    await _save();
    if (mounted) Navigator.of(context).pop(true);
  }

  Future<void> _reset() async {
    await _library?.resetTaste();
    if (!mounted) return;
    setState(() {
      _taste = MusicTaste.empty;
      _related.clear();
    });
    _go(_Step.genres);
  }

  // --- Focus -------------------------------------------------------------------------

  /// After a step change ([force]) the remote goes to the step's tiles;
  /// after something loaded, only when it isn't on the field or a tile.
  void _focusGridSoon({bool force = false}) {
    if (!_tv) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!force) {
        if (_field.hasFocus || _grid.hasFocus) return;
        if (_buttons.any((b) => b.hasFocus) && _grid.count == 0) return;
      }
      if (!_grid.focusCurrent() && !_field.hasFocus) {
        _buttons[2].requestFocus();
      }
    });
  }

  void _focusTop() {
    if (_step == _Step.artists) {
      _field.requestFocus();
    } else if (!_grid.focusFirst()) {
      _buttons[2].requestFocus();
    }
  }

  // --- Building ------------------------------------------------------------------------

  ({String title, String hint, int count}) get _heading => switch (_step) {
        _Step.genres => (
            title: tr('Genres'),
            hint: tr('Pick the kinds of music you like.'),
            count: _taste.genres.length,
          ),
        _Step.countries => (
            title: tr('Countries'),
            hint: tr(
                'Optional: countries whose charts and artists you want to see.'),
            count: _taste.countries.length,
          ),
        _Step.artists => (
            title: tr('Artists'),
            hint: tr(
                'Pick artists you like: their songs and stations fill your Home.'),
            count: _taste.artists.length,
          ),
      };

  @override
  Widget build(BuildContext context) {
    final tv = context.watch<AppPreferences?>()?.isTelevision ?? false;
    final side = tv ? 40.0 : 18.0;
    final heading = _heading;
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) unawaited(_save());
      },
      child: Scaffold(
        backgroundColor: MusicStyle.background,
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(side, tv ? 24 : 12, side, 4),
                child: Row(
                  children: [
                    if (!tv)
                      IconButton(
                        icon: const Icon(Icons.arrow_back),
                        color: Colors.white,
                        tooltip: tr('Back'),
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                              '${tr('Make V-Musik yours')} · '
                              '${tr('Step {n} of {total}', {
                                    'n': '${_step.index + 1}',
                                    'total': '3'
                                  })}',
                              style: MusicStyle.kicker),
                          const SizedBox(height: 2),
                          Text(heading.title,
                              style: MusicStyle.shelfTitle(context, tv: tv)),
                        ],
                      ),
                    ),
                    if (heading.count > 0)
                      Text(tr('{n} picked', {'n': '${heading.count}'}),
                          style: TextStyle(
                              color: Theme.of(context).colorScheme.primary,
                              fontSize: 15)),
                  ],
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(side, 2, side, 8),
                child: Text(heading.hint,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style:
                        const TextStyle(color: MusicStyle.muted, fontSize: 15)),
              ),
              if (_step == _Step.artists) _searchField(side),
              Expanded(child: _body(side, tv)),
              _buttonRow(side, tv),
            ],
          ),
        ),
      ),
    );
  }

  Widget _searchField(double side) => Padding(
        padding: EdgeInsets.fromLTRB(side, 0, side, 6),
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, event) {
            if (event is KeyUpEvent || TvTextFieldGate.isEditing(_field)) {
              return KeyEventResult.ignored;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowDown &&
                _field.hasFocus) {
              if (!_grid.focusFirst()) _buttons[2].requestFocus();
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowUp &&
                _field.hasFocus) {
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: TvTextFieldGate(
            focusNode: _field,
            // Typing redraws the field alone (its X), not the artists under it.
            builder: (context, readOnly) => ListenableBuilder(
              listenable: _text,
              builder: (context, _) => TextField(
                key: const ValueKey('personalize-search'),
                controller: _text,
                focusNode: _field,
                readOnly: readOnly,
                textInputAction: TextInputAction.search,
                style: const TextStyle(fontSize: 17, color: Colors.white),
                decoration: InputDecoration(
                  hintText: tr('Search for an artist'),
                  prefixIcon: const Icon(Icons.search),
                  isDense: true,
                  filled: true,
                  fillColor: Colors.white.withValues(alpha: 0.08),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(30),
                      borderSide: BorderSide.none),
                  focusedBorder: gatedFieldRing(context, readOnly),
                  suffixIcon: _query.isEmpty && _text.text.isEmpty
                      ? null
                      : ExcludeFocus(
                          child: IconButton(
                            icon: const Icon(Icons.close),
                            tooltip: tr('Clear'),
                            onPressed: _clearSearch,
                          ),
                        ),
                ),
                onSubmitted: (q) => unawaited(_search(q)),
              ),
            ),
          ),
        ),
      );

  Widget _body(double side, bool tv) {
    switch (_step) {
      case _Step.genres:
        final genres = _genres;
        if (genres == null) {
          return _genresFailed
              ? _message(musicUnavailableText(),
                  action: tr('Retry'), onAction: _loadGenres)
              : const Center(child: CircularProgressIndicator());
        }
        return _gridOf(
          side: side,
          tv: tv,
          count: genres.length,
          minTile: tv ? 200 : 150,
          tileHeight: tv ? 62 : 56,
          tile: (i, node) {
            final g = genres[i];
            return _PickTile(
              key: ValueKey('personalize-genre-$i'),
              focusNode: node,
              label: g.title,
              picked: _taste.genres.any((x) => _sameGenre(x, g)),
              onTap: () => _toggleGenre(g),
            );
          },
        );
      case _Step.countries:
        final countries = _countryOrder();
        return _gridOf(
          side: side,
          tv: tv,
          count: countries.length,
          minTile: tv ? 230 : 160,
          tileHeight: tv ? 62 : 56,
          tile: (i, node) {
            final c = countries[i];
            return _PickTile(
              key: ValueKey('personalize-country-${c.code}'),
              focusNode: node,
              label: '${MusicTaste.flagOf(c.code)}  ${c.name}',
              picked: _taste.countries.contains(c.code),
              onTap: () => _toggleCountry(c.code),
            );
          },
        );
      case _Step.artists:
        if (_searching || (_artistsLoading && _artists.isEmpty)) {
          return const Center(child: CircularProgressIndicator());
        }
        final list = _found ?? _artists;
        if (list.isEmpty) {
          return _message(_found != null
              ? tr('No artists found.')
              : tr('Search for an artist you like.'));
        }
        final size = tv ? 104.0 : 84.0;
        return _gridOf(
          side: side,
          tv: tv,
          count: list.length,
          minTile: size + 40,
          tileHeight: size + 52,
          tile: (i, node) {
            final a = list[i];
            return _ArtistTile(
              key: ValueKey('personalize-artist-${a.id}'),
              focusNode: node,
              artist: a,
              size: size,
              picked: _taste.artists.any((x) => x.id == a.id),
              onTap: () => _toggleArtist(a, at: i),
            );
          },
        );
    }
  }

  /// The device's country first (when the charts have it), then A to Z.
  List<({String code, String name})> _countryOrder() {
    final here = PlatformDispatcher.instance.locale.countryCode?.toUpperCase();
    const all = MusicTaste.chartCountries;
    return [
      ...all.where((c) => c.code == here),
      ...all.where((c) => c.code != here),
    ];
  }

  Widget _message(String text, {String? action, VoidCallback? onAction}) =>
      Center(
        child: SingleChildScrollView(
          child: MusicEmpty(
            icon: Icons.music_note,
            text: text,
            action: action,
            onAction: onAction,
            focusNode: action == null ? null : _grid.retry,
          ),
        ),
      );

  Widget _gridOf({
    required double side,
    required bool tv,
    required int count,
    required double minTile,
    required double tileHeight,
    required Widget Function(int i, FocusNode node) tile,
  }) =>
      LayoutBuilder(builder: (context, box) {
        const gap = 10.0;
        final width = box.maxWidth - side * 2;
        final columns = math.max(2, ((width + gap) / (minTile + gap)).floor());
        final tileWidth = (width - gap * (columns - 1)) / columns;
        _grid
          ..count = count
          ..columns = columns;
        return Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, event) {
            if (event is KeyUpEvent) return KeyEventResult.ignored;
            return _grid.onKey(event.logicalKey,
                    up: _step == _Step.artists ? _field.requestFocus : null,
                    down: () => _buttons[2].requestFocus())
                ? KeyEventResult.handled
                : KeyEventResult.ignored;
          },
          child: SingleChildScrollView(
            // Each step (and a search's answer) starts at its top: one
            // scroll view kept across steps stayed where the last one was.
            key: ValueKey('personalize-grid-${_step.name}-${_found != null}'),
            padding: EdgeInsets.fromLTRB(side, 6, side, 16),
            child: Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (var i = 0; i < count; i++)
                  SizedBox(
                    width: tileWidth,
                    height: tileHeight,
                    child: tile(i, _grid.node(i)),
                  ),
              ],
            ),
          ),
        );
      });

  Widget _buttonRow(double side, bool tv) {
    final last = _step == _Step.artists;
    final canReset = !_taste.isEmpty || _savedSig.isNotEmpty;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) {
        if (event is KeyUpEvent) return KeyEventResult.ignored;
        final key = event.logicalKey;
        final at = _buttons.indexWhere((b) => b.hasFocus);
        if (at < 0) return KeyEventResult.ignored;
        if (key == LogicalKeyboardKey.arrowUp) {
          if (!_grid.focusCurrent()) _focusTop();
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.arrowDown) return KeyEventResult.handled;
        if (key == LogicalKeyboardKey.arrowLeft ||
            key == LogicalKeyboardKey.arrowRight) {
          final step = key == LogicalKeyboardKey.arrowRight ? 1 : -1;
          for (var to = at + step;
              to >= 0 && to < _buttons.length;
              to += step) {
            if (_buttons[to].context?.mounted ?? false) {
              _buttons[to].requestFocus();
              break;
            }
          }
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Padding(
        padding: EdgeInsets.fromLTRB(side, 6, side, tv ? 22 : 12),
        child: Row(
          children: [
            if (canReset)
              TextButton(
                key: const ValueKey('personalize-reset'),
                focusNode: _buttons[0],
                onPressed: () => unawaited(_reset()),
                child: Text(tr('Reset')),
              ),
            const Spacer(),
            OutlinedButton(
              key: const ValueKey('personalize-back'),
              focusNode: _buttons[1],
              onPressed: _back,
              child: Text(tr('Back')),
            ),
            const SizedBox(width: 12),
            FilledButton(
              key: const ValueKey('personalize-next'),
              focusNode: _buttons[2],
              onPressed: _next,
              child: Text(last ? tr('Done') : tr('Next')),
            ),
          ],
        ),
      ),
    );
  }
}

/// The remote in a step's grid: its tiles' nodes, the one it was last on,
/// and its moves (explicit: Flutter's direction search between tiles of a
/// Wrap jumped rows).
class _GridFocus {
  final _nodes = <int, FocusNode>{};
  final retry = FocusNode(debugLabel: 'personalize-retry');
  int count = 0;
  int columns = 1;
  int last = 0;

  FocusNode node(int i) => _nodes.putIfAbsent(i, () {
        final n = FocusNode(debugLabel: 'personalize-$i');
        n.addListener(() {
          if (n.hasFocus) last = i;
        });
        return n;
      });

  static bool _built(FocusNode n) => n.context?.mounted ?? false;

  int? get _focused {
    for (final e in _nodes.entries) {
      if (e.value.hasFocus) return e.key;
    }
    return null;
  }

  /// A new step: its tiles aren't laid out yet.
  void reset() {
    last = 0;
    count = 0;
  }

  bool get hasFocus => _focused != null || retry.hasFocus;

  bool focusFirst() {
    last = 0;
    return focusCurrent();
  }

  bool focusCurrent() {
    if (count == 0) {
      if (_built(retry)) {
        retry.requestFocus();
        return true;
      }
      return false;
    }
    final n = node(math.min(last, count - 1));
    if (!_built(n)) return false;
    n.requestFocus();
    return true;
  }

  /// An arrow on a tile: true when it was used.
  bool onKey(LogicalKeyboardKey key,
      {VoidCallback? up, required VoidCallback down}) {
    final at = _focused;
    if (at == null) return false;
    int? to;
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (at % columns == 0) return true;
      to = at - 1;
    } else if (key == LogicalKeyboardKey.arrowRight) {
      if (at % columns == columns - 1 || at + 1 >= count) return true;
      to = at + 1;
    } else if (key == LogicalKeyboardKey.arrowUp) {
      if (at - columns < 0) {
        up?.call();
        return true;
      }
      to = at - columns;
    } else if (key == LogicalKeyboardKey.arrowDown) {
      final below = at + columns;
      if (below < count) {
        to = below;
      } else if (at ~/ columns < (count - 1) ~/ columns) {
        to = count - 1; // the last, shorter row
      } else {
        down();
        return true;
      }
    } else {
      return false;
    }
    last = to;
    final n = node(to);
    if (_built(n)) n.requestFocus();
    return true;
  }

  void dispose() {
    for (final n in _nodes.values) {
      n.dispose();
    }
    _nodes.clear();
    retry.dispose();
  }
}

/// A genre / country: its name, lit gold and ticked when picked.
class _PickTile extends StatelessWidget {
  const _PickTile({
    super.key,
    required this.focusNode,
    required this.label,
    required this.picked,
    required this.onTap,
  });

  final FocusNode focusNode;
  final String label;
  final bool picked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return MusicTile(
      focusNode: focusNode,
      onTap: onTap,
      builder: (context, focused) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: picked
              ? accent.withValues(alpha: 0.22)
              : Colors.white.withValues(alpha: 0.07),
          borderRadius: BorderRadius.circular(MusicStyle.corner - 2),
          border: Border.all(
              color: picked ? accent.withValues(alpha: 0.7) : Colors.white12),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 16,
                      color: Colors.white,
                      fontWeight: FontWeight.w500)),
            ),
            if (picked) Icon(Icons.check_circle, color: accent, size: 22),
          ],
        ),
      ),
    );
  }
}

/// An artist: round picture, name, a tick when picked.
class _ArtistTile extends StatelessWidget {
  const _ArtistTile({
    super.key,
    required this.focusNode,
    required this.artist,
    required this.size,
    required this.picked,
    required this.onTap,
  });

  final FocusNode focusNode;
  final MusicCollection artist;
  final double size;
  final bool picked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return MusicTile(
      focusNode: focusNode,
      onTap: onTap,
      padding: const EdgeInsets.all(4),
      builder: (context, focused) => Column(
        children: [
          Stack(
            children: [
              Container(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                      color: picked ? accent : Colors.transparent, width: 3),
                ),
                child: MusicArt(
                    url: artist.thumbnail,
                    size: size - 6,
                    round: true,
                    icon: Icons.person),
              ),
              if (picked)
                Positioned(
                  right: 0,
                  bottom: 0,
                  child: Container(
                    decoration: const BoxDecoration(
                        color: Colors.black, shape: BoxShape.circle),
                    child: Icon(Icons.check_circle, color: accent, size: 26),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(artist.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(
                  fontSize: 14, color: Colors.white, height: 1.15)),
        ],
      ),
    );
  }
}
