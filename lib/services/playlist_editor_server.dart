import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;

import '../models/channel.dart';
import '../models/playlist_profile.dart';
import '../l10n/l10n.dart';
import 'epg_channel_info.dart';
import 'playlist_editor_epg.dart';
import '../utils/group_regions.dart';
import '../utils/name_cleanup_presets.dart';
import 'phone_pairing_service.dart' show privateLanIpv4;
import 'playback_service.dart';
import 'playlist_edits.dart';
import 'playlist_manager.dart';
import 'playlist_session.dart';
import 'real_4k_channels.dart';
import 'storage_service.dart';
import 'stream_probe.dart';
import 'user_groups.dart' show GroupRef;
import '../utils/title_search.dart';

/// The playlist editor's local web server (Settings > Playlist editor):
/// a phone (QR) or a PC (typed address + 6-digit code) on the same network
/// edits the TV's playlists. Everything stays on the device; nothing goes
/// through the relay. Only open while the editor screen is on screen.
class PlaylistEditorServer extends ChangeNotifier {
  PlaylistEditorServer(this._playlists, this._playback, this._storage);

  final PlaylistManager _playlists;
  final PlaybackService _playback;
  final StorageService _storage;

  /// The Groups tab's Undo (owner, 2026-12-03: "add a Undo to the group
  /// page"): before each Save groups, what it replaced, newest last, per
  /// `playlist|kind`, up to [_maxGroupUndo]. Kept for the app's run (the
  /// server comes and goes with the editor screen; a Discord user merged two
  /// groups, couldn't get them back and deleted the playlist).
  static final Map<String, List<_GroupsSnapshot>> _groupUndo = {};
  static const _maxGroupUndo = 10;

  static void _pushGroupUndo(PlaylistSession s, String kind) {
    final list = _groupUndo.putIfAbsent('${s.profile.id}|$kind', () => []);
    list.add(_GroupsSnapshot.of(s, kind));
    if (list.length > _maxGroupUndo) list.removeAt(0);
  }

  static int _groupUndoCount(PlaylistSession s, String kind) =>
      _groupUndo['${s.profile.id}|$kind']?.length ?? 0;

  @visibleForTesting
  static void clearGroupUndo() => _groupUndo.clear();

  HttpServer? _server;
  String? _address;
  String code = '';
  int _badCodes = 0;
  String? _html;

  /// `http://10.0.0.46:8790` (null until started / without a LAN address).
  String? get address => _address;

  /// QR target: the address with the code, so a phone signs in at once.
  String? get qrUrl => _address == null ? null : '$_address/#$code';

  /// [qrUrl] that also opens [playlistId]'s [tab] ('groups'), on [kind]
  /// ('tv' / 'vod' / 'series') there: Group Management's "Use your phone".
  String? qrUrlFor({String? playlistId, String? tab, String? kind}) {
    final base = qrUrl;
    if (base == null) return null;
    return [
      base,
      if (playlistId != null) 'pl=${Uri.encodeComponent(playlistId)}',
      if (tab != null) 'tab=$tab',
      if (kind != null) 'kind=$kind',
    ].join('&');
  }

  /// False while Add Playlist's "Choose groups first" is open: a Movies /
  /// TV Shows category shown from the phone waits for the download that
  /// starts after Confirm, as on the TV (`GroupManagementScreen.deferLoading`).
  bool loadShownGroups = true;

  /// Set when the last change came from the phone/PC (the TV shows it).
  String? lastChange;

  // Stream test state.
  bool probing = false;
  int probeDone = 0;
  int probeTotal = 0;
  String? probeCurrent;
  String? probeStopReason;
  bool _stopProbe = false;
  String? _probePlaylist;

  /// Streams per test run: 22 in a row from one IP preceded a provider
  /// block (Trex 403, 2026-11-02), cause unconfirmed.
  static const maxProbe = 60;

  Future<void> start() async {
    _html ??= await rootBundle.loadString('assets/editor/editor.html');
    code = _newCode();
    final ip = await privateLanIpv4();
    HttpServer? server;
    // A fixed port is easy to type on a PC; fall back to any free one.
    for (var port = 8790; port < 8800 && server == null; port++) {
      try {
        server = await HttpServer.bind(InternetAddress.anyIPv4, port);
      } catch (_) {}
    }
    server ??= await HttpServer.bind(InternetAddress.anyIPv4, 0);
    // A big playlist's channel list is ~9 MB of JSON (56k channels):
    // ~1 MB gzipped, which every browser accepts (Discord, 2026-11-19).
    server.autoCompress = true;
    _server = server;
    _address = 'http://${ip?.address ?? '127.0.0.1'}:${server.port}';
    server.listen(
      _handle,
      onError: (Object e) {
        debugPrint('PlaylistEditor: server error $e');
      },
    );
    notifyListeners();
  }

  Future<void> stop() async {
    _stopProbe = true;
    // A pending reload still runs: links made just before closing count.
    final pending = _guideReload;
    if (pending != null && pending.isActive) {
      pending.cancel();
      unawaited(refreshGuide?.call());
    }
    final s = _server;
    _server = null;
    await s?.close(force: true);
  }

  /// Movies ('vod') or TV Shows ('series') categories for the page's
  /// Groups tab: the same shape as the live groups (`t` the provider's
  /// name, `d` the name shown: a rename is display only, never a merge), in
  /// the TV's order with hidden flags (this tab's own, see `GroupHides`).
  Map<String, Object?> _categoriesJson(PlaylistSession s, String kind) {
    final groups = kind == 'vod' ? s.vodGroups : s.seriesGroups;
    final titles = <String>[];
    final counts = <String, int>{};
    for (final g in groups) {
      if (!counts.containsKey(g.title)) titles.add(g.title);
      counts[g.title] = (counts[g.title] ?? 0) + g.channels.length;
    }
    return {
      'kind': kind,
      'restricted': s.isRestrictedViewer(),
      'groups': [
        for (final t in titles)
          {
            't': t,
            'd': s.edits.categoryLabel(kind, t) ?? t,
            if (counts[t]! > 0) 'n': counts[t],
          },
      ],
      'order': [
        for (final t in titles)
          {'d': t, if (s.isSavedHiddenIn(kind, t)) 'h': 1},
      ],
      'shown': titles,
      'regions': [
        for (final r in GroupRegions.detect(titles))
          {
            'k': r.key,
            if (r.flag != null) 'f': r.flag,
            if (r.country) 'c': 1,
            't': r.titles,
          },
      ],
    };
  }

  static String _newCode() {
    final r = Random.secure();
    return List.generate(6, (_) => r.nextInt(10)).join();
  }

  // ------------------------------------------------------------- HTTP

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    res.headers
      ..set('Cache-Control', 'no-store')
      ..set('Referrer-Policy', 'no-referrer')
      ..set('X-Content-Type-Options', 'nosniff')
      ..set('X-Frame-Options', 'DENY');
    try {
      final path = req.uri.path;
      if (path == '/' && req.method == 'GET') {
        res.headers.contentType = ContentType.html;
        res.write(_html ?? '');
        return;
      }
      if (!path.startsWith('/api/')) {
        res.statusCode = HttpStatus.notFound;
        return;
      }
      if (req.headers.value('x-editor-code') != code) {
        // Ten wrong codes: a new code, shown on the TV only.
        if (++_badCodes >= 10) {
          _badCodes = 0;
          code = _newCode();
          notifyListeners();
        }
        res.statusCode = HttpStatus.unauthorized;
        return;
      }
      final body = req.method == 'POST' ? await _readBody(req) : null;
      if (req.headers.value('x-editor-viewer') case final viewer?) {
        if (viewer != _storage.getActiveViewerId()) {
          res.statusCode = HttpStatus.conflict;
          res.headers.contentType = ContentType.json;
          res.write(
            jsonEncode({
              'error': tr('The viewer changed. Reopen the playlist editor.'),
            }),
          );
          return;
        }
      }
      final out = await _route(req.method, path, req.uri.queryParameters, body);
      if (out == null) {
        res.statusCode = HttpStatus.notFound;
        return;
      }
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode(out));
    } catch (e) {
      debugPrint('PlaylistEditor: request failed: $e');
      res.statusCode = HttpStatus.badRequest;
    } finally {
      await res.close();
    }
  }

  static Future<Object?> _readBody(HttpRequest req) async {
    final bytes = <int>[];
    await for (final chunk in req.timeout(const Duration(seconds: 20))) {
      bytes.addAll(chunk);
      if (bytes.length > 4 * 1024 * 1024) throw StateError('too large');
    }
    return jsonDecode(utf8.decode(bytes, allowMalformed: true));
  }

  Future<Object?> _route(
    String method,
    String path,
    Map<String, String> q,
    Object? body,
  ) async {
    switch ((method, path)) {
      case ('GET', '/api/playlists'):
        return {
          'viewer': _storage.getActiveViewerId(),
          'epgTexts': editorEpgTexts(),
          'copyFallback': _storage.getCopyFallback(),
          'crossFallback': _storage.getCrossPlaylistFallback(),
          'merge': _storage.getMergePlaylists(),
          'probeMax': maxProbe,
          'playlists': [
            for (final p in _playlists.profiles)
              if (_playlists.editorSession(p.id) case final s?)
                {
                  'id': p.id,
                  'name': p.name,
                  'enabled': p.enabled,
                  'count': s.allLiveChannels.length,
                },
          ],
        };
      case ('GET', '/api/channels'):
        final s = _session(q['pl']);
        return s == null ? null : _channelsJson(s);
      case ('POST', '/api/preview'):
        final s = _session(q['pl']);
        if (s == null || body is! Map) return null;
        final draft = PlaylistEdits.fromJson(body['edits']);
        draft.probes.addAll(s.edits.probes);
        final hidden = draft.apply(s.allLiveChannels,
            inHiddenGroup: (c) => s.savedHiddenGroups.contains(s.liveGroupOf(c)));
        final names = {
          for (final c in s.allLiveChannels)
            if (c.nameOverride != null) c.rawId: c.nameOverride,
        };
        s.applyEdits(); // back to the saved layer
        final groups = _groupTitlesJson(s, draft);
        final saved = _groupTitlesJson(s, s.edits);
        return {
          'hidden': hidden.toList(),
          'names': names,
          'gt': groups,
          // Groups whose title the draft changes.
          'groupsRenamed': {
            for (final t in s.sourceTvGroupTitles.toSet())
              if ((groups[t] ?? t) != (saved[t] ?? t)) t,
          }.length,
        };
      case ('POST', '/api/edits'):
        final s = _session(q['pl']);
        if (s == null || body is! Map) return null;
        final rawLogos = body['edits'] is Map ? body['edits']['logos'] : null;
        if (rawLogos is Map &&
            rawLogos.values.any((v) => v is! String || epgLogoUrl(v) == null)) {
          return {
            'error': tr(
              'Logo URLs must be HTTP(S) links of at most 1000 characters.',
            ),
          };
        }
        final next = PlaylistEdits.fromJson(body['edits']);
        // The page never edits test results; keep the TV's.
        next.probes
          ..clear()
          ..addAll(s.edits.probes);
        final before = s.edits;
        await s.saveEdits(next);
        await _playlists.carryRuleGroupRenames(s.profile.id, before);
        lastChange = s.profile.name;
        notifyListeners();
        return {'hidden': s.editHidden.length};
      case ('POST', '/api/settings'):
        if (body is! Map) return null;
        if (body['copyFallback'] is bool) {
          await _storage.setCopyFallback(body['copyFallback'] as bool);
        }
        if (body['crossFallback'] is bool) {
          await _storage.setCrossPlaylistFallback(
            body['crossFallback'] as bool,
          );
        }
        if (body['merge'] is bool) {
          await _storage.setMergePlaylists(body['merge'] as bool);
          _playlists.recomputeMerge();
          _playlists.notifyListeners();
        }
        return {'ok': true};
      case ('GET', '/api/groups/all'):
        // Mix playlists in groups (Discord, Ruben2020): every playlist's
        // live groups in one list, in the TV's mixed order.
        await _playlists.ensureLiveChannelsLoaded();
        return {
          'mix': _playlists.mixGroupPlaylists,
          'groups': [
            for (final g in _playlists.mixedTvGroups)
              {
                'k': PlaylistManager.mixedGroupKey(g.playlistId, g.title),
                'pl': g.playlistId,
                'p': _playlists.playlistNameFor(g.playlistId),
                'd': g.title,
                if (g.isHidden) 'h': 1,
              },
          ],
        };
      case ('POST', '/api/groups/all'):
        if (body is! Map || body['order'] is! List) return null;
        await _playlists.ensureLiveChannelsLoaded();
        final turnedOn = !_playlists.mixGroupPlaylists;
        await _playlists.setMixedGroupOrder([
          for (final x in body['order'] as List)
            if (x is String) x,
        ]);
        // Saving this order is asking for it on the TV.
        if (turnedOn) await _playlists.setMixGroupPlaylists(true);
        lastChange = tr('All playlists');
        notifyListeners();
        return {'ok': true, 'turnedOn': turnedOn};
      case ('GET', '/api/groups')
          when q['kind'] == 'vod' || q['kind'] == 'series':
        final s = _session(q['pl']);
        if (s == null) return null;
        return {
          ..._categoriesJson(s, q['kind']!),
          'undo': _groupUndoCount(s, q['kind']!),
        };
      case ('POST', '/api/groups')
          when q['kind'] == 'vod' || q['kind'] == 'series':
        final s = _session(q['pl']);
        if (s == null || body is! Map) return null;
        _pushGroupUndo(s, q['kind']!);
        if (body['names'] is Map && !s.isRestrictedViewer()) {
          await s.setCategoryNames(q['kind']!, {
            for (final e in (body['names'] as Map).entries)
              if (e.key is String && e.value is String)
                e.key as String: e.value as String,
          });
        }
        await s.setGroupLayout(q['kind']!,
            order: body['order'] is List
                ? [
                    for (final x in body['order'] as List)
                      if (x is String) x,
                  ]
                : null,
            hidden: body['hidden'] is List
                ? {
                    for (final x in body['hidden'] as List)
                      if (x is String) x,
                  }
                : null,
            loadNewlyShown: loadShownGroups);
        lastChange = s.profile.name;
        notifyListeners();
        return {'ok': true};
      case ('GET', '/api/groups'):
        final s = _session(q['pl']);
        if (s == null) return null;
        // Xtream live lists load on first need.
        await s.ensureLiveChannelsLoaded();
        final counts = <String, int>{
          for (final t in s.sourceTvGroupTitles) t: 0,
        };
        for (final c in s.allLiveChannels) {
          counts[c.group] = (counts[c.group] ?? 0) + 1;
        }
        final shown = s.tvGroups.map((g) => g.title).toList();
        return {
          'restricted': s.isRestrictedViewer(),
          // Provider groups, each with the title it shows under.
          'groups': [
            for (final title in counts.keys)
              {
                't': title,
                'd': s.edits.groupTitle(title),
                // Its name without a rename: what the group rules make of
                // the provider's (the page sends only names that differ).
                if (s.edits.ruleGroupTitle(title) != title)
                  'r': s.edits.ruleGroupTitle(title),
                'n': counts[title],
              },
          ],
          // Shown groups in their order, with hidden flags.
          'order': [
            for (final g in s.tvGroups)
              {'d': g.title, if (s.savedHiddenGroups.contains(g.title)) 'h': 1},
          ],
          'shown': shown,
          // Saves Undo can take back (Groups tab).
          'undo': _groupUndoCount(s, 'tv'),
          // Countries / shared prefixes of the shown groups (same detection
          // as the TV's Group management), for the page's country chips and
          // "Keep only these countries".
          'regions': [
            for (final r in GroupRegions.detect(shown))
              {
                'k': r.key,
                if (r.flag != null) 'f': r.flag,
                if (r.country) 'c': 1,
                't': r.titles,
              },
          ],
        };
      case ('GET', '/api/groupdest'):
        // Where Move / Copy can put channels: the viewer's own groups and
        // the playlists; `to=<playlist id>` lists that playlist's groups.
        // A kid profile can use it too (the editor sits behind the parent
        // PIN), but its allowlist still decides what shows: `restricted`
        // lets the page say so.
        final s = _session(q['pl']);
        if (s == null) return null;
        final to = q['to'];
        if (to != null) {
          final t = _session(to);
          if (t == null || !t.profile.enabled) return null;
          // Xtream live lists load on first need.
          await t.ensureLiveChannelsLoaded();
          return {
            'groups': [
              for (final g in t.tvGroups)
                {
                  't': g.title,
                  'n': _playlists.liveGroupCount(to, g.title),
                  if (t.savedHiddenGroups.contains(g.title)) 'h': 1,
                },
            ],
          };
        }
        return {
          'restricted': s.isRestrictedViewer(),
          'own': [
            for (final g in _playlists.userGroups)
              {'t': g, 'n': _playlists.liveGroupCount(null, g)},
          ],
          'playlists': [
            for (final p in _playlists.profiles)
              if (p.enabled && _playlists.editorSession(p.id) != null)
                {'id': p.id, 'name': p.name},
          ],
        };
      case ('GET', '/api/order'):
        // One group's channels as the TV lists them, for the editor's
        // Channel order window (a custom group spans playlists).
        final s = _session(q['pl']);
        final g = q['g'];
        if (s == null || g == null || g.isEmpty) return null;
        await s.ensureLiveChannelsLoaded();
        final own = _playlists.isUserGroup(g);
        final names = {for (final p in _playlists.profiles) p.id: p.name};
        final list = _playlists.visibleChannels(
            playlistId: own ? null : s.profile.id,
            groupTitle: g,
            category: 'tv');
        return {
          'own': own,
          'total': list.length,
          'channels': [
            for (final c in list.take(3000))
              {
                'id': c.id,
                'n': c.name,
                if (c.logoUrl != null && c.logoUrl!.isNotEmpty) 'l': c.logoUrl,
                if (c.playlistId != s.profile.id) 'p': names[c.playlistId],
                if (c.number != null) 'no': c.number,
              },
          ],
        };
      case ('POST', '/api/numbers'):
        // Channel order > Number from… (di5cord20, Discord 2026-12-11: a
        // group laid out like his cable lineup): editor channel numbers by
        // composite id, any playlist's (a custom group spans playlists);
        // null = back to the provider's. Saved on the TV at once.
        return _setNumbers(body);
      case ('POST', '/api/order'):
        final s = _session(q['pl']);
        if (s == null || body is! Map) return null;
        final g = body['g'], ids = body['ids'];
        if (g is! String || g.isEmpty || ids is! List || ids.length > 3000) {
          return null;
        }
        if (!ids.every((x) => x is String)) return null;
        final ok = await _playlists.setChannelOrder(
            s.profile.id, g, ids.cast<String>());
        if (!ok) return null;
        lastChange = s.profile.name;
        notifyListeners();
        return {'ok': true};
      // The Favourites tab (Thefibertek, Discord 2026-12-05: "edit my
      // channels list and order in the FAVORITE group"): the viewer's
      // favourite live channels across playlists, as the TV lists them.
      case ('GET', '/api/favorites'):
        await _playlists.ensureLiveChannelsLoaded();
        return _favoritesJson();
      case ('GET', '/api/favorites/find'):
        return _findForFavorites(q['q'] ?? '', q['pl']);
      case ('POST', '/api/favorites/order'):
        // Every shown favourite's id in the new order (the first
        // [maxFavoriteRows]; the rest follow in their order).
        if (body is! Map) return null;
        final ids = body['ids'];
        if (ids is! List ||
            ids.length > maxFavoriteRows ||
            !ids.every((x) => x is String)) {
          return null;
        }
        await _playlists.ensureLiveChannelsLoaded();
        await _playlists.orderFavoriteLiveChannels(ids.cast<String>(),
            mixPlaylists: _storage.getMixFavoritePlaylists());
        _favoritesChanged();
        return _favoritesJson();
      case ('POST', '/api/favorites/remove'):
        // Starred channels only: one there because its group is starred
        // would only get a star of its own (`toggleFavorite`); the page
        // offers to unstar the group instead.
        if (body is! Map) return null;
        final ids = _stringSet(body['ids']);
        await _playlists.ensureLiveChannelsLoaded();
        final shown = _favoriteChannels();
        final skipped = [
          for (final c in shown)
            if (ids.contains(c.id) && !c.isFavorite) c.id,
        ];
        final starred = [
          for (final c in shown)
            if (ids.contains(c.id) && c.isFavorite) c,
        ];
        final removed = await _playlists.setLiveFavorites(starred, false);
        if (removed > 0) _favoritesChanged();
        final after = _favoriteChannels();
        final listed = {for (final c in after) c.id};
        return {
          ..._favoritesJson(after),
          'removed': removed,
          'skipped': skipped,
          // Unstarred but still listed: their group is starred too.
          'stay': [
            for (final c in starred)
              if (listed.contains(c.id)) c.id,
          ],
        };
      case ('POST', '/api/favorites/group'):
        // Unstars (or, for the page's Undo, stars again) a live group of a
        // playlist: every channel of it leaves (or joins) Favourites.
        if (body is! Map) return null;
        final playlistId = body['pl'], title = body['group'];
        if (playlistId is! String || title is! String) return null;
        final s = _session(playlistId);
        if (s == null) return null;
        final star = body['star'] == true;
        if (star && !s.tvGroups.any((g) => g.title == title)) {
          return {'error': 'That group no longer exists.'};
        }
        await _playlists.ensureLiveChannelsLoaded();
        var changed = 0;
        if (s.isGroupFavorited(title) != star) {
          await _playlists.setGroupFavorited(playlistId, title, star);
          changed = 1;
          _favoritesChanged();
        }
        return {..._favoritesJson(), 'changed': changed};
      case ('POST', '/api/favorites/add'):
        // Composite ids (`playlistId::rawId`) of live channels the viewer
        // sees, from any playlist (the tab's search).
        if (body is! Map) return null;
        final ids = _stringSet(body['ids']);
        if (ids.isEmpty || ids.length > maxFavoriteRows) return null;
        await _playlists.ensureLiveChannelsLoaded();
        final picked = <String, Channel>{};
        for (final c in _playlists.visibleChannels(category: 'tv')) {
          if (c.isLive && ids.contains(c.id)) picked.putIfAbsent(c.id, () => c);
        }
        final added = await _playlists.setLiveFavorites(picked.values, true);
        if (added > 0) _favoritesChanged();
        final after = _favoriteChannels();
        final listed = {for (final c in after) c.id};
        return {
          ..._favoritesJson(after),
          'added': added,
          'unknown': [
            for (final id in ids)
              if (!picked.containsKey(id)) id,
          ],
          // Starred, but its own group is hidden: the TV leaves it out.
          'notShown': [
            for (final id in picked.keys)
              if (!listed.contains(id)) id,
          ],
        };
      case ('POST', '/api/place'):
        return _place(_session(q['pl']), body);
      case ('POST', '/api/unplace'):
        final s = _session(q['pl']);
        if (s == null || body is! Map) return null;
        final ids = _stringSet(body['ids']);
        final n = await _playlists.unplaceChannels([
          for (final c in s.allLiveChannels)
            if (ids.contains(c.rawId)) c,
        ]);
        if (n > 0) {
          lastChange = s.profile.name;
          notifyListeners();
        }
        return {'changed': n, 'placements': _placementsJson(s)};
      case ('POST', '/api/groups/undo'):
        // Puts the groups back as they were before the last Save groups.
        final s = _session(q['pl']);
        final kind = q['kind'] ?? 'tv';
        if (s == null || !const {'tv', 'vod', 'series'}.contains(kind)) {
          return null;
        }
        final list = _groupUndo['${s.profile.id}|$kind'];
        if (list == null || list.isEmpty) {
          return {'ok': false, 'undo': 0};
        }
        await list.removeLast().restore(s);
        lastChange = s.profile.name;
        notifyListeners();
        return {'ok': true, 'undo': list.length};
      case ('POST', '/api/groups'):
        final s = _session(q['pl']);
        if (s == null || body is! Map) return null;
        _pushGroupUndo(s, 'tv');
        final names = <String, String>{};
        if (body['names'] is Map) {
          for (final e in (body['names'] as Map).entries) {
            final v = e.value;
            if (e.key is String &&
                v is String &&
                v.trim().isNotEmpty &&
                v.trim() != s.edits.ruleGroupTitle(e.key as String)) {
              names[e.key as String] =
                  v.trim().length > 120 ? v.trim().substring(0, 120) : v.trim();
            }
          }
        }
        s.edits.groupNames
          ..clear()
          ..addAll(names);
        await s.saveEdits(s.edits);
        await s.setTvGroupLayout(
          order: body['order'] is List
              ? [
                  for (final x in body['order'] as List)
                    if (x is String) x,
                ]
              : null,
          hidden: body['hidden'] is List
              ? {
                  for (final x in body['hidden'] as List)
                    if (x is String) x,
                }
              : null,
        );
        lastChange = s.profile.name;
        notifyListeners();
        return {'ok': true};
      case ('GET', '/api/gate'):
        final s = _session(q['pl']);
        if (s == null) return null;
        final api = s.xtreamApi;
        ({int? max, int? active}) gate = (max: null, active: null);
        if (api != null) {
          try {
            gate = await api.connectionStatus();
          } catch (_) {}
        }
        return {
          'max': gate.max,
          'active': gate.active,
          'playing': _playback.currentChannel != null,
          'xtream': api != null,
        };
      case ('POST', '/api/probe'):
        final s = _session(q['pl']);
        if (s == null || body is! Map || body['accept'] != true) return null;
        final ids = {
          if (body['ids'] is List)
            for (final x in body['ids'] as List)
              if (x is String) x,
        };
        final error = await _startProbe(s, ids);
        return {'started': error == null, 'error': error};
      case ('GET', '/api/epg'):
        final s = _session(q['pl']);
        if (s == null) return null;
        return {
          'extra': s.profile.extraEpgUrls,
          'hasMain': s.profile.mainEpgUrls.isNotEmpty,
          'loading': guideLoading?.call() ?? false,
          'sources': editorGuideSources(s.profile),
        };
      case ('POST', '/api/epg'):
        final s = _session(q['pl']);
        if (s == null || body is! Map) return null;
        final add = (body['add'] as String?)?.trim();
        final remove = body['remove'] as String?;
        final urls = List<String>.from(s.profile.extraEpgUrls);
        if (add != null && add.isNotEmpty) {
          final uri = Uri.tryParse(add);
          if (uri == null ||
              !(uri.scheme == 'http' || uri.scheme == 'https') ||
              uri.host.isEmpty) {
            return {'error': 'Enter a full http(s):// link to an XMLTV file.'};
          }
          if (urls.length >= PlaylistProfile.maxExtraGuides) {
            return {
              'error': 'Up to ${PlaylistProfile.maxExtraGuides} extra guides '
                  'per playlist.'
            };
          }
          if (!urls.contains(add) && !s.profile.mainEpgUrls.contains(add)) {
            urls.add(add);
          }
        }
        if (remove != null) urls.remove(remove);
        await _playlists.updatePlaylist(s.profile.copyWith(extraEpgUrls: urls));
        lastChange = s.profile.name;
        notifyListeners();
        if (add != null && add.isNotEmpty) unawaited(refreshGuide?.call());
        return {'extra': urls};
      case ('GET', '/api/epg/search'):
        final s = _session(q['pl']);
        if (s == null) return null;
        return {
          'results': editorGuideSearch(
            s.profile,
            (url) => guideChannels?.call(url) ?? const [],
            q['q'] ?? '',
            source: q['source'],
          ),
        };
      case ('POST', '/api/epg/refresh'):
        if (_session(q['pl']) == null) return null;
        if (!(guideLoading?.call() ?? false)) unawaited(refreshGuide?.call());
        return {'ok': true};
      case ('POST', '/api/epg/link'):
        final s = _session(q['pl']);
        if (s == null || body is! Map) return null;
        final id = (body['id'] as String?)?.trim();
        final linked = id == null || id.isEmpty ? null : id;
        final many = body['rs'];
        if (many is List && many.every((r) => r is String)) {
          // Several ticked channels at once (Discord, 2026-11-20: 17 copies
          // of one channel, one guide): one write, picked by hand.
          if (many.isEmpty || many.length > 5000) return null;
          await s.restoreEpgIdOverrides(
            {for (final r in many.cast<String>()) r: linked},
            isAuto: false,
          );
        } else if (body['r'] is String) {
          await s.setEpgIdOverride(body['r'] as String, linked);
        } else {
          return null;
        }
        // The guide only keeps programmes for channels it knows: load the
        // newly linked ids once the user is done linking.
        _guideReload?.cancel();
        _guideReload = Timer(
          const Duration(seconds: 20),
          () => unawaited(refreshGuide?.call()),
        );
        return {'ok': true};
      case ('POST', '/api/probe/stop'):
        _stopProbe = true;
        return {'ok': true};
      case ('GET', '/api/probe'):
        return {
          'running': probing,
          'done': probeDone,
          'total': probeTotal,
          'current': probeCurrent,
          'stopped': probeStopReason,
          'pl': _probePlaylist,
        };
    }
    return null;
  }

  PlaylistSession? _session(String? id) =>
      id == null ? null : _playlists.editorSession(id);

  /// `POST /api/numbers` {numbers: {`playlistId::rawId`: n or null}}: each
  /// playlist's editor layer gets its channels' numbers (null removes one).
  Future<Object?> _setNumbers(Object? body) async {
    if (body is! Map || body['numbers'] is! Map) return null;
    final given = body['numbers'] as Map;
    if (given.length > 3000) return null;
    final byPlaylist = <String, Map<String, int?>>{};
    for (final e in given.entries) {
      final id = e.key;
      if (id is! String) return null;
      final cut = id.indexOf('::');
      if (cut <= 0 || cut + 2 >= id.length) return null;
      final n = e.value == null ? null : PlaylistEdits.numberOf(e.value);
      if (e.value != null && n == null) {
        return {
          'error': 'Channel numbers are whole numbers from 1 to '
              '${PlaylistEdits.maxNumber}.',
        };
      }
      (byPlaylist[id.substring(0, cut)] ??= {})[id.substring(cut + 2)] = n;
    }
    var changed = 0;
    final names = <String>[];
    for (final e in byPlaylist.entries) {
      final s = _session(e.key);
      if (s == null) continue;
      final next = PlaylistEdits.decode(s.edits.encode());
      var mine = 0;
      for (final n in e.value.entries) {
        if (next.numbers[n.key] == n.value) continue;
        if (n.value == null) {
          next.numbers.remove(n.key);
        } else {
          next.numbers[n.key] = n.value!;
        }
        mine++;
      }
      if (mine == 0) continue;
      await s.saveEdits(next);
      changed += mine;
      names.add(s.profile.name);
    }
    if (changed > 0) {
      lastChange = names.join(', ');
      notifyListeners();
    }
    return {'ok': true, 'changed': changed};
  }

  static Set<String> _stringSet(Object? list) => {
        if (list is List)
          for (final x in list)
            if (x is String) x,
      };

  // ------------------------------------------------------- favourites

  /// Favourites the tab lists and orders at once (like Channel order's
  /// 3000): the rest follow in their order.
  static const maxFavoriteRows = 3000;

  /// The TV's Favourites list for the viewer in use: Mix playlists in
  /// Favourites and Sort favourites as the TV applies them (the setting is
  /// the TV's, never written from here).
  List<Channel> _favoriteChannels() => _playlists.orderedFavoriteLiveChannels(
      mixPlaylists: _storage.getMixFavoritePlaylists());

  void _favoritesChanged() {
    lastChange = tr('Favourites');
    notifyListeners();
  }

  Map<String, String> _playlistNames() =>
      {for (final p in _playlists.profiles) p.id: p.name};

  /// The tab's list: [shown] (default: [_favoriteChannels]) with the TV's
  /// mix and sort, so the page can say why the order looks the way it does.
  Map<String, Object?> _favoritesJson([List<Channel>? shown]) {
    final list = shown ?? _favoriteChannels();
    final names = _playlistNames();
    return {
      'mix': _storage.getMixFavoritePlaylists(),
      'sort': _playlists.favoriteLiveSort.name,
      'total': list.length,
      // Where the search can add from: the playlists this viewer sees.
      'playlists': [
        for (final p in _playlists.shownProfiles) {'id': p.id, 'name': p.name},
      ],
      'items': [
        for (final c in list.take(maxFavoriteRows)) _favoriteJson(c, names),
      ],
    };
  }

  /// One row. `via`: `star` (starred itself) or `group` (only there because
  /// its group is starred); `group` names the starred group, also on a
  /// starred row whose group is starred too (taking its star away leaves it
  /// listed).
  Map<String, Object?> _favoriteJson(Channel c, Map<String, String> names) {
    final s = _playlists.editorSession(c.playlistId);
    // The title Favourites matches starred groups by (`_favoritesOf`).
    final own = s?.liveGroupOf(c);
    return {
      'id': c.id,
      'n': c.name,
      if (c.logoUrl case final l? when l.isNotEmpty) 'l': l,
      'pl': c.playlistId,
      'pn': names[c.playlistId] ?? '',
      'g': _playlists.liveGroupOf(c),
      'via': c.isFavorite ? 'star' : 'group',
      if (own != null && s!.isGroupFavorited(own)) 'group': own,
    };
  }

  /// Channel names (and the provider's, when renamed) folded once while the
  /// editor is open, kept with each channel object as Search does: folding
  /// every name on each letter took ~3 s for 68k channels on an Onn box
  /// (LOG-GT8TZG), and [TitleSearch.rank]'s shared cache would be emptied
  /// for the TV's Search. Gone with the server.
  final _folded = Expando<(String, FoldedTitle, FoldedTitle?)>('editor names');

  (FoldedTitle, FoldedTitle?) _foldedNames(Channel c) {
    final name = c.name;
    final hit = _folded[c];
    if (hit != null && identical(hit.$1, name)) return (hit.$2, hit.$3);
    final provider =
        c.nameOverride == null ? null : TitleSearch.prepare(c.sourceName);
    final folded = TitleSearch.prepare(name);
    _folded[c] = (name, folded, provider);
    return (folded, provider);
  }

  /// The tab's search: visible live channels of every playlist the viewer
  /// sees (or of [playlistId]), best matches first (the TV's Search
  /// matching), at most 60, each saying whether it is a favourite already:
  /// `f` starred, `gf` listed through its starred group.
  Future<Map<String, Object?>> _findForFavorites(
      String query, String? playlistId) async {
    final search = TitleSearch(query);
    if (search.isEmpty) return {'total': 0, 'results': const []};
    final one = playlistId != null && playlistId.isNotEmpty;
    if (one && !_playlists.isPlaylistEnabled(playlistId)) {
      return {'total': 0, 'results': const []};
    }
    await _playlists.ensureLiveChannelsLoaded();
    final list = _playlists.visibleChannels(
        playlistId: one ? playlistId : null, category: 'tv');
    final hits = <(int, int, Channel)>[];
    for (final (i, c) in list.indexed) {
      if (!c.isLive) continue;
      final (name, provider) = _foldedNames(c);
      var rank = search.rankFolded(name);
      final byProvider = provider == null ? null : search.rankFolded(provider);
      if (byProvider != null && (rank == null || byProvider < rank)) {
        rank = byProvider;
      }
      if (rank != null) hits.add((rank, i, c));
    }
    hits.sort((a, b) => a.$1 != b.$1 ? a.$1 - b.$1 : a.$2 - b.$2);
    final listed = {for (final c in _favoriteChannels()) c.id};
    final names = _playlistNames();
    final seen = <String>{};
    return {
      'total': hits.length,
      'results': [
        for (final (_, _, c) in hits)
          if (seen.length < 60 && seen.add(c.id))
            {
              'id': c.id,
              'n': c.name,
              if (c.logoUrl case final l? when l.isNotEmpty) 'l': l,
              'pl': c.playlistId,
              'pn': names[c.playlistId] ?? '',
              'g': _playlists.liveGroupOf(c),
              if (c.isFavorite) 'f': 1 else if (listed.contains(c.id)) 'gf': 1,
            },
      ],
    };
  }

  /// Move / Copy to a group. Body: `ids` (rawIds of [s]), `mode`
  /// (`move` | `copy`) and `to`: `{own: title}`, `{newOwn: name}` or
  /// `{playlist: id, group: title}`. Applied at once (not part of the
  /// editor's Save), for the active viewer.
  Future<Object?> _place(PlaylistSession? s, Object? body) async {
    if (s == null || body is! Map) return null;
    final ids = _stringSet(body['ids']);
    if (ids.isEmpty) return {'error': 'Select channels first.'};
    final to = body['to'];
    if (to is! Map) return {'error': 'Pick a group.'};
    GroupRef? dest;
    if (to['own'] is String) {
      final title = to['own'] as String;
      if (!_playlists.userGroups.contains(title)) {
        return {'error': 'That group no longer exists.'};
      }
      dest = GroupRef.own(title);
    } else if (to['newOwn'] is String) {
      var name = (to['newOwn'] as String).trim();
      if (name.isEmpty) return {'error': 'Type a name for the new group.'};
      if (name.length > 120) name = name.substring(0, 120);
      dest = GroupRef.own(await _playlists.createUserGroup(name));
    } else if (to['playlist'] is String && to['group'] is String) {
      final t = _session(to['playlist'] as String);
      final group = to['group'] as String;
      if (t == null ||
          !t.profile.enabled ||
          !t.tvGroups.any((g) => g.title == group)) {
        return {'error': 'That group no longer exists.'};
      }
      dest = GroupRef.provider(t.profile.id, group);
    }
    if (dest == null) return {'error': 'Pick a group.'};
    final copy = body['mode'] == 'copy';
    final result = await _playlists.placeChannels(
      [
        for (final c in s.allLiveChannels)
          if (ids.contains(c.rawId)) c,
      ],
      dest,
      copy: copy,
    );
    if (result.changed > 0) {
      lastChange = s.profile.name;
      notifyListeners();
    }
    return {
      'changed': result.changed,
      'skipped': result.skipped,
      'group': _playlists.placementLabel(dest, fromPlaylistId: s.profile.id),
      'placements': _placementsJson(s),
    };
  }

  /// rawId -> where the channel was moved (`mv`) / groups that also show
  /// it (`cp`), for the channels of [s] that were moved or copied.
  Map<String, Object?> _placementsJson(PlaylistSession s) => {
        for (final c in s.allLiveChannels)
          if (_playlists.placementOf(c) case final p?)
            c.rawId: {
              if (p.moved != null) 'mv': p.moved,
              if (p.copies.isNotEmpty) 'cp': p.copies,
            },
      };

  /// Provider live group -> the title it shows under with [e], for the
  /// groups [e] renames (explicit names, merges and group rename rules):
  /// the page's Channels tab shows them without knowing the rules.
  Map<String, String> _groupTitlesJson(PlaylistSession s, PlaylistEdits e) => {
        if (e.renamesGroups)
          for (final t in s.sourceTvGroupTitles.toSet())
            if (e.groupTitle(t) != t) t: e.groupTitle(t),
      };

  Map<String, Object?> _channelsJson(PlaylistSession s) {
    final e = s.edits;
    return {
      'edits': e.toJson(),
      'gt': _groupTitlesJson(s, e),
      // Rules & cleanup > the preset menu (NameCleanupPresets): the
      // country ones list the tags this playlist uses.
      'presets': NameCleanupPresets.json(
          names: [for (final c in s.allLiveChannels) c.sourceName],
          groups: s.sourceTvGroupTitles),
      'channels': [
        for (final c in s.allLiveChannels)
          {
            'r': c.rawId,
            'n': c.sourceName,
            if (c.nameOverride != null) 'd': c.nameOverride,
            'g': c.group,
            if (c.sourceLogoUrl != null) 'l': c.sourceLogoUrl,
            // The provider's channel number (the page shows the editor's
            // own from edits.numbers).
            if (c.sourceNumber != null) 'no': c.sourceNumber,
            if (s.hiddenChannels.contains(c.rawId)) 'th': 1,
            if (s.editHidden.contains(c.rawId)) 'eh': 1,
            if (s.savedHiddenGroups.contains(s.liveGroupOf(c))) 'gh': 1,
            if (_playlists.placementOf(c) case final p?) ...{
              if (p.moved != null) 'mv': p.moved,
              if (p.copies.isNotEmpty) 'cp': p.copies,
            },
            if (c.epgIdOverride != null) 'eo': c.epgIdOverride,
            'q': e.copyRank(c),
            // Duplicates' order: picture, then frame rate, then audio.
            if (e.fpsRank(c) > 0) 'qf': e.fpsRank(c),
            // 5.1 or more measured: above the 2.0 copies in Duplicates.
            if (e.audioRank(c) > 1) 'qa': 1,
            if (e.probes[c.rawId] case final p?) 'p': p.label,
            if (!s.isLiveHidden(c.rawId) && _epgMissing(c)) 'ne': 1,
          },
      ],
    };
  }

  /// Hook for "no guide data" (set by the TV screen from EpgService).
  bool Function(Channel)? hasNoGuide;

  /// Source-aware channel directory, a full reload and loading state.
  Iterable<EpgChannelInfo> Function(String)? guideChannels;
  Future<void> Function()? refreshGuide;
  bool Function()? guideLoading;
  Timer? _guideReload;
  bool _epgMissing(Channel c) => hasNoGuide?.call(c) ?? false;

  // ------------------------------------------------------------- test

  Future<String?> _startProbe(PlaylistSession s, Set<String> ids) async {
    if (probing) return 'A test is already running.';
    if (_playback.currentChannel != null) {
      return 'Stop the video on the TV first: the test needs the connection.';
    }
    final api = s.xtreamApi;
    if (api != null) {
      try {
        final gate = await api.connectionStatus();
        final max = gate.max ?? 0;
        final active = gate.active ?? 0;
        if (max > 0 && active >= max) {
          return 'All $max connection(s) of this account are in use right now. '
              'Try again when nobody is watching.';
        }
      } catch (_) {}
    }
    final targets = [
      for (final c in s.allLiveChannels)
        if (ids.contains(c.rawId) && c.url.isNotEmpty) c,
    ];
    if (targets.isEmpty) return 'No channels selected.';
    if (targets.length > maxProbe) {
      return 'At most $maxProbe streams per test (you picked '
          '${targets.length}): many connections in a row can get an account '
          'blocked. Pick fewer, wait a few minutes between tests.';
    }
    _probePlaylist = s.profile.id;
    unawaited(_runProbe(s, targets));
    return null;
  }

  Future<void> _runProbe(PlaylistSession s, List<Channel> targets) async {
    probing = true;
    _stopProbe = false;
    probeDone = 0;
    probeTotal = targets.length;
    probeStopReason = null;
    notifyListeners();
    final probe = StreamProbe();
    var failuresInARow = 0;
    try {
      for (final c in targets) {
        if (_stopProbe) {
          probeStopReason = 'Stopped.';
          break;
        }
        if (_playback.currentChannel != null) {
          probeStopReason = 'Stopped: a video started on the TV.';
          break;
        }
        probeCurrent = c.sourceName;
        notifyListeners();
        final r = await probe.probe(c);
        s.edits.probes[c.rawId] = r;
        // A measured picture size counts like playing it: the gold 4K tag
        // on the TV appears (or goes) without playing each channel.
        if (r.ok && (r.height != null || r.width != null)) {
          Real4kChannels.record(c.id, r.width ?? 0, r.height ?? 0);
        }
        probeDone++;
        if (StreamProbe.isRefusal(r)) {
          probeStopReason =
              'Stopped: the provider refused the connection (${r.error}). '
              'Wait before testing again.';
          break;
        }
        failuresInARow = r.ok ? 0 : failuresInARow + 1;
        if (failuresInARow >= 5) {
          probeStopReason = 'Stopped: 5 streams in a row failed.';
          break;
        }
        if (probeDone % 10 == 0) await s.saveEdits(s.edits);
        // Let the provider see the connection close before the next one.
        await Future<void>.delayed(const Duration(milliseconds: 2500));
      }
    } finally {
      probe.close();
      await s.saveEdits(s.edits);
      probing = false;
      probeCurrent = null;
      probeStopReason ??= 'Done.';
      notifyListeners();
    }
  }
}

/// One Save groups' worth of state: the editor's group names (Live TV) or
/// category names (Movies / TV Shows), the order and hidden groups.
class _GroupsSnapshot {
  _GroupsSnapshot(this.kind, this.names, this.order, this.hidden);

  factory _GroupsSnapshot.of(PlaylistSession s, String kind) {
    final titles = kind == 'tv'
        ? {for (final g in s.tvGroups) g.title}
        : {
            for (final g in kind == 'vod' ? s.vodGroups : s.seriesGroups)
              g.title
          };
    return _GroupsSnapshot(
      kind,
      Map.of(s.edits.categoryNames(kind) ?? s.edits.groupNames),
      List.of(s.groupOrder[kind] ?? const <String>[]),
      {...titles.where((t) => s.isSavedHiddenIn(kind, t))},
    );
  }

  final String kind;
  final Map<String, String> names;
  final List<String> order;
  final Set<String> hidden;

  Future<void> restore(PlaylistSession s) async {
    if (kind == 'tv') {
      // A new object: the TV tab's signature reads the edits' identity.
      final next = PlaylistEdits.fromJson(s.edits.toJson());
      next.groupNames
        ..clear()
        ..addAll(names);
      await s.saveEdits(next);
    } else if (!s.isRestrictedViewer()) {
      await s.setCategoryNames(kind, names);
    }
    await s.setGroupLayout(kind, order: order, hidden: hidden);
  }
}
