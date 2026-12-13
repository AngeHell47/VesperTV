// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/l10n.dart';
import '../../services/music/music_models.dart';
import '../../services/music/music_player.dart';
import '../../services/music/music_search_filter.dart';
import '../../services/music/music_catalog.dart';
import '../../widgets/phone_pill_bar.dart';
import '../../widgets/tv_text_field_gate.dart';
import 'music_menus.dart';
import 'music_page_screen.dart';
import 'music_widgets.dart';

/// Search: words completing what's typed while typing, then everything
/// YouTube Music finds (top result, songs, albums, artists, playlists).
class MusicSearchTab extends StatefulWidget {
  const MusicSearchTab({
    super.key,
    required this.tv,
    this.initialQuery,
    this.onUpTop,
    this.onDownEnd,
    this.firstRow,
    this.ytm,
  });

  final bool tv;
  final String? initialQuery;
  final VoidCallback? onUpTop;
  final VoidCallback? onDownEnd;

  /// Down from the tabs lands on the search field.
  final MusicFirstRow? firstRow;

  /// Tests: the music asked (else [MusicCatalog.current]).
  @visibleForTesting
  final MusicCatalog? ytm;

  @override
  State<MusicSearchTab> createState() => _MusicSearchTabState();
}

class _MusicSearchTabState extends State<MusicSearchTab> {
  final _field = FocusNode(debugLabel: 'music-search-field');
  final _text = TextEditingController();
  final _rows = MusicRows();
  Timer? _typing;

  MusicCatalog get _ytm => widget.ytm ?? MusicCatalog.current;

  // One counter per kind of request: with one for all three, typing while
  // a search or a filter loaded dropped its answer and left its spinner on
  // until the next search (alpha 1195 review). A new search outdates all
  // three (suggestions and filters belong to the words before it).
  int _suggestAsked = 0;
  int _searchAsked = 0;
  int _filterAsked = 0;

  ({List<String> words, List<Object> items})? _suggestions;
  MusicSearchResults? _results;
  List<MusicTrack> _songs = const [];
  bool _searching = false;
  bool _failed = false;
  String _query = '';

  /// A filter chip picked (null = Everything) and what it found.
  ({String label, String params})? _filter;
  MusicSearchResults? _filtered;
  bool _filtering = false;

  Future<void> _pickFilter(({String label, String params})? filter) async {
    setState(() {
      _filter = filter;
      _filtered = null;
      _filtering = filter != null;
    });
    final ticket = ++_filterAsked;
    if (filter == null) return;
    try {
      final found = await _ytm.searchFiltered(_query, filter.params);
      if (!mounted || ticket != _filterAsked) return;
      setState(() {
        _filtered = found;
        _filtering = false;
      });
    } on MusicUnavailable {
      if (!mounted || ticket != _filterAsked) return;
      setState(() => _filtering = false);
    }
  }

  /// Everything + YouTube Music's own chips (their names in its language).
  (String, Widget) _filterChips(MusicSearchResults results) {
    final filters = [null, ...results.filters];
    final handle = _rows.row('filters')..count = filters.length;
    return (
      'filters',
      SizedBox(
        key: const ValueKey('music-search-filters'),
        height: 58,
        child: ListView.builder(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.fromLTRB(widget.tv ? 24 : 14, 8, 14, 4),
          itemCount: filters.length,
          itemBuilder: (context, i) {
            final f = filters[i];
            final on = f?.params == _filter?.params;
            return Padding(
              padding: const EdgeInsets.only(right: 8),
              child: MusicTile(
                focusNode: handle.node(i),
                onFocus: () => handle.last = i,
                onTap: () => unawaited(_pickFilter(f)),
                radius: 24,
                builder: (context, focused) => Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
                  decoration: BoxDecoration(
                    color: on
                        ? Colors.white.withValues(alpha: 0.85)
                        : Colors.white.withValues(alpha: 0.09),
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: Text(f?.label ?? tr('Everything'),
                      style: TextStyle(
                          fontSize: 16,
                          color: on ? Colors.black : Colors.white)),
                ),
              ),
            );
          },
        ),
      )
    );
  }

  /// A filter's answer: one list of that kind.
  List<(String, Widget)> _filteredRows(MusicSearchResults found) {
    final items = <Object>[
      ...found.songs,
      ...found.videos,
      ...found.albums,
      ...found.artists,
      ...found.playlists,
    ];
    return [
      for (final (i, item) in items.indexed)
        (
          'f-$i',
          Padding(
            key: ValueKey('music-filtered-$i'),
            padding: EdgeInsets.symmetric(horizontal: widget.tv ? 20 : 8),
            child: item is MusicTrack
                ? SongRow(
                    song: item,
                    focusNode: _rows.row('f-$i').node(0),
                    onTap: () => unawaited(MusicPlayer.instance.playSong(item)),
                    onHold: () => unawaited(showSongMenu(context, item)),
                  )
                : _CollectionRow(
                    item: item as MusicCollection,
                    focusNode: _rows.row('f-$i').node(0)),
          )
        ),
    ];
  }

  bool _focusField() {
    _field.requestFocus();
    return true;
  }

  @override
  void initState() {
    super.initState();
    widget.firstRow?.attach(_focusField);
    final q = widget.initialQuery;
    if (q != null && q.trim().isNotEmpty) {
      _text.text = q;
      unawaited(_search(q));
    } else if (!widget.tv) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _field.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    widget.firstRow?.detach(_focusField);
    _typing?.cancel();
    _field.dispose();
    _text.dispose();
    _rows.dispose();
    super.dispose();
  }

  void _onTyped(String text) {
    _typing?.cancel();
    if (text.trim().isEmpty) {
      setState(() => _suggestions = null);
      return;
    }
    _typing = Timer(const Duration(milliseconds: 300), () async {
      final ticket = ++_suggestAsked;
      try {
        final typed = text.trim();
        final s = await _ytm.suggestions(typed);
        if (mounted && ticket == _suggestAsked) {
          setState(() => _suggestions =
              (words: s.words, items: MusicSearchFilter(typed).items(s.items)));
        }
      } on MusicUnavailable {
        // The search itself says so.
      }
    });
  }

  Future<void> _search(String query) async {
    final q = query.trim();
    if (q.isEmpty) return;
    _typing?.cancel();
    final ticket = ++_searchAsked;
    _suggestAsked++;
    _filterAsked++;
    setState(() {
      _query = q;
      _searching = true;
      _filtering = false;
      _failed = false;
      _suggestions = null;
    });
    try {
      final results = await Future.wait([
        _ytm.search(q),
        _ytm.searchSongs(q),
      ]);
      if (!mounted || ticket != _searchAsked) return;
      setState(() {
        _results = results[0] as MusicSearchResults;
        _songs = results[1] as List<MusicTrack>;
        _filter = null;
        _filtered = null;
        _searching = false;
      });
      if (widget.tv) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _rows.first?.focus();
        });
      }
    } on MusicUnavailable {
      if (!mounted || ticket != _searchAsked) return;
      setState(() {
        _searching = false;
        _failed = true;
      });
    }
  }

  void _pick(String words) {
    _text.text = words;
    _text.selection = TextSelection.collapsed(offset: words.length);
    unawaited(_search(words));
  }

  Widget _fieldRow() => Padding(
        padding: EdgeInsets.fromLTRB(widget.tv ? 28 : 16, 12, 16, 6),
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, event) {
            if (event is KeyUpEvent || TvTextFieldGate.isEditing(_field)) {
              return KeyEventResult.ignored;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowUp &&
                _field.hasFocus) {
              widget.onUpTop?.call();
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowDown &&
                _field.hasFocus &&
                _rows.first != null) {
              _rows.first!.focus();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: TvTextFieldGate(
            focusNode: _field,
            builder: (context, readOnly) => TextField(
              controller: _text,
              focusNode: _field,
              readOnly: readOnly,
              textInputAction: TextInputAction.search,
              style: const TextStyle(fontSize: 18, color: Colors.white),
              decoration: InputDecoration(
                hintText: tr('Songs, albums, artists'),
                prefixIcon: const Icon(Icons.search),
                filled: true,
                fillColor: Colors.white.withValues(alpha: 0.08),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(30),
                    borderSide: BorderSide.none),
                focusedBorder: gatedFieldRing(context, readOnly),
                suffixIcon: _text.text.isEmpty
                    ? null
                    : ExcludeFocus(
                        child: IconButton(
                          icon: const Icon(Icons.close),
                          tooltip: tr('Clear'),
                          onPressed: () {
                            _text.clear();
                            setState(() {
                              _suggestions = null;
                              _results = null;
                              _songs = const [];
                              _query = '';
                            });
                          },
                        ),
                      ),
              ),
              onChanged: (text) {
                setState(() {});
                _onTyped(text);
              },
              onSubmitted: _search,
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final rows = <(String, Widget)>[];
    final suggestions = _suggestions;
    final results = _results;
    if (suggestions != null) {
      final words = suggestions.words.take(6).toList();
      rows.addAll([
        for (final (i, w) in words.indexed)
          (
            'word-$i',
            Padding(
              key: ValueKey('music-word-$w'),
              padding: EdgeInsets.symmetric(horizontal: widget.tv ? 20 : 8),
              child: MusicTile(
                focusNode: _rows.row('word-$i').node(0),
                onTap: () => _pick(w),
                radius: 10,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                builder: (context, focused) => Row(children: [
                  const Icon(Icons.search, color: Colors.white38, size: 20),
                  const SizedBox(width: 14),
                  Expanded(
                      child: Text(w,
                          style: const TextStyle(
                              fontSize: 17, color: Colors.white))),
                  const Icon(Icons.north_west, color: Colors.white24, size: 18),
                ]),
              ),
            )
          ),
        if (suggestions.items.isNotEmpty)
          (
            'quick',
            MusicCardShelf(
              key: const ValueKey('music-quick'),
              handle: _rows.row('quick'),
              title: tr('Top results'),
              count: suggestions.items.length,
              tv: widget.tv,
              cardSize: widget.tv ? 150 : 130,
              card: (context, i, node, size, onFocus) => musicItemCard(
                  context, suggestions.items[i],
                  node: node, size: size, onFocus: onFocus),
            )
          ),
      ]);
    } else if (results != null) {
      rows.add(_filterChips(results));
      if (_filter != null) {
        if (_filtered case final found?) rows.addAll(_filteredRows(found));
      } else {
        final top = results.top;
        final songs = _songs.isNotEmpty ? _songs : results.songs;
        rows.addAll([
          if (top != null)
            (
              'top',
              MusicCardShelf(
                key: ValueKey('music-top-$_query'),
                handle: _rows.row('top'),
                title: tr('Top result'),
                count: 1 + results.topTracks.length,
                tv: widget.tv,
                cardSize: widget.tv ? 170 : 150,
                card: (context, i, node, size, onFocus) => musicItemCard(
                    context, i == 0 ? top : results.topTracks[i - 1],
                    node: node, size: size, onFocus: onFocus),
              )
            ),
          if (songs.isNotEmpty)
            (
              'songs',
              SongGridShelf(
                key: ValueKey('music-songs-$_query'),
                handle: _rows.row('songs'),
                title: tr('Songs'),
                songs: songs,
                tv: widget.tv,
                onPlay: (i) =>
                    unawaited(MusicPlayer.instance.playSong(songs[i])),
                onHold: (song) => unawaited(showSongMenu(context, song)),
              )
            ),
          for (final (key, title, items) in [
            ('albums', tr('Albums'), results.albums),
            ('artists', tr('Artists'), results.artists),
            ('playlists', tr('Playlists'), results.playlists),
            // Only videos that share the words typed: YouTube Music pads a
            // vague search's Videos with unrelated popular ones.
            (
              'videos',
              tr('Videos'),
              MusicSearchFilter(_query).videos(results.videos)
            ),
          ])
            if (items.isNotEmpty)
              (
                key,
                MusicCardShelf(
                  key: ValueKey('music-$key-$_query'),
                  handle: _rows.row(key),
                  title: title,
                  count: items.length,
                  tv: widget.tv,
                  cardSize: widget.tv ? 170 : 150,
                  card: (context, i, node, size, onFocus) => musicItemCard(
                      context, items[i],
                      node: node, size: size, onFocus: onFocus),
                )
              ),
        ]);
      }
    }
    _rows.order([for (final (k, _) in rows) k]);
    final bottom = 24 + PhonePillInset.of(context);
    return Column(children: [
      _fieldRow(),
      Expanded(
        child: MusicRowsKeys(
          rows: _rows,
          onUpTop: () => _field.requestFocus(),
          onDownEnd: widget.onDownEnd,
          child: SingleChildScrollView(
            padding: EdgeInsets.only(bottom: bottom),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_searching || _filtering)
                  const Padding(
                      padding: EdgeInsets.all(50),
                      child: Center(child: CircularProgressIndicator()))
                else if (_failed)
                  MusicEmpty(
                      icon: Icons.cloud_off,
                      text: musicUnavailableText(),
                      action: tr('Retry'),
                      onAction: () => unawaited(_search(_query)))
                else if (results != null && results.isEmpty && _songs.isEmpty)
                  MusicEmpty(
                      icon: Icons.search_off,
                      text: tr(
                          'Nothing found for "{query}".', {'query': _query})),
                for (final (_, w) in rows) w,
              ],
            ),
          ),
        ),
      ),
    ]);
  }
}

/// An album / artist / playlist in a filtered search: a row that opens it.
class _CollectionRow extends StatelessWidget {
  const _CollectionRow({required this.item, required this.focusNode});

  final MusicCollection item;
  final FocusNode focusNode;

  @override
  Widget build(BuildContext context) => MusicTile(
        focusNode: focusNode,
        onTap: () => unawaited(openMusicPage(context, item)),
        radius: 10,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        builder: (context, focused) => Row(children: [
          MusicArt(
              url: item.thumbnail,
              size: 52,
              round: item.kind == MusicCollectionKind.artist,
              radius: 6,
              icon: item.kind == MusicCollectionKind.artist
                  ? Icons.person
                  : Icons.album),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 16.5,
                        color: Colors.white,
                        fontWeight: FontWeight.w500)),
                if (item.subtitle case final s?)
                  Text(s,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 14, color: MusicStyle.muted)),
              ],
            ),
          ),
          const Icon(Icons.chevron_right, color: Colors.white38),
        ]),
      );
}
