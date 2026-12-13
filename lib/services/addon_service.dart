import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;

import '../l10n/l10n.dart';
import '../models/channel.dart';
import '../utils/app_store.dart';
import '../utils/title_search.dart';
import 'search_title_groups.dart' show searchTitleParts;
import 'storage_service.dart';

/// A Stremio-protocol add-on the user turned on. Only its `subtitles`
/// resource is used here; stream add-ons are Media Hub sources
/// (`ArchiveService`).
class Addon {
  const Addon({
    required this.manifestUrl,
    required this.name,
    this.description = '',
    this.enabled = false,
  });

  final String manifestUrl;
  final String name;
  final String description;
  final bool enabled;

  /// Where its resources live: the manifest URL minus `/manifest.json`.
  String get baseUrl {
    final u = manifestUrl.trim();
    return u.endsWith('/manifest.json')
        ? u.substring(0, u.length - '/manifest.json'.length)
        : u.replaceAll(RegExp(r'/+$'), '');
  }

  Addon copyWith({bool? enabled}) => Addon(
        manifestUrl: manifestUrl,
        name: name,
        description: description,
        enabled: enabled ?? this.enabled,
      );

  Map<String, dynamic> toJson() => {
        'url': manifestUrl,
        'name': name,
        'description': description,
        'enabled': enabled,
      };

  factory Addon.fromJson(Map<String, dynamic> j) => Addon(
        manifestUrl: j['url'] as String,
        name: (j['name'] as String?) ?? j['url'] as String,
        description: (j['description'] as String?) ?? '',
        enabled: j['enabled'] == true,
      );
}

/// One subtitle an add-on offers for the playing movie/episode.
class OnlineSubtitle {
  const OnlineSubtitle({
    required this.url,
    required this.lang,
    required this.addonName,
    this.fileName,
    this.matched,
  });

  final String url;

  /// ISO 639-2 as add-ons send it ("fre", "eng", "spa").
  final String lang;
  final String addonName;
  final String? fileName;

  /// What it was fetched for, for the log: the Cinemeta title and year the
  /// name matched, or the title's own IMDb id. Null = the stream's own.
  final String? matched;
}

/// Subtitle add-ons (Settings > Add-ons) and the lookups behind the
/// player's "Online" subtitles. Nothing runs until the user switches an
/// add-on on; the official OpenSubtitles add-on is listed, off, so it's one
/// switch away (owner's call). Titles are matched to an IMDb id through
/// Cinemeta (Stremio's free metadata add-on, no key), which is what
/// subtitle add-ons are keyed by. Xtream movies/episodes only: those are
/// the ones whose title, year and episode the app knows.
class AddonService {
  AddonService(this._storage);

  final StorageService _storage;

  static const openSubtitlesManifest =
      'https://opensubtitles-v3.strem.io/manifest.json';
  static const _cinemeta = 'https://v3-cinemeta.strem.io';
  static const _timeout = Duration(seconds: 15);

  static const _defaults = [
    Addon(
      manifestUrl: openSubtitlesManifest,
      name: 'OpenSubtitles v3',
      description: 'OpenSubtitles v3 Addon for Stremio',
    ),
  ];

  /// Name matches already made, by channel id (null = nothing found).
  static final Map<String, _ImdbMatch?> _imdbCache = {};

  List<Addon> get addons {
    if (kAppStoreBinary || appStoreBuild) return const [];
    final raw = _storage.getAddonsJson();
    if (raw == null) return _defaults;
    try {
      return [
        for (final j in jsonDecode(raw) as List)
          Addon.fromJson(Map<String, dynamic>.from(j as Map)),
      ];
    } catch (_) {
      return _defaults;
    }
  }

  bool get anyEnabled => addons.any((a) => a.enabled);

  Future<void> save(List<Addon> list) =>
      _storage.setAddonsJson(jsonEncode([for (final a in list) a.toJson()]));

  /// Reads an add-on's manifest. Null when the link isn't an add-on or it
  /// offers no subtitles (the only resource used here).
  static Future<Addon?> fetchManifest(String url) async {
    var u = url.trim();
    if (!kAppStoreBinary && u.startsWith('stremio://')) {
      u = 'https://${u.substring(10)}';
    }
    if (!u.endsWith('/manifest.json')) {
      u = '${u.replaceAll(RegExp(r'/+$'), '')}/manifest.json';
    }
    final r = await http.get(Uri.parse(u)).timeout(_timeout);
    if (r.statusCode != 200) return null;
    final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
    final resources = (j['resources'] as List? ?? const [])
        .map((e) => e is Map ? e['name']?.toString() : e?.toString());
    if (!resources.contains('subtitles')) return null;
    return Addon(
      manifestUrl: u,
      name: (j['name'] as String?) ?? u,
      description: (j['description'] as String?) ?? '',
      enabled: true,
    );
  }

  /// Whether [channel] is something an add-on can find subtitles for:
  /// a provider movie/episode, or a Media Hub title with an IMDb id.
  static bool supports(Channel channel) {
    final raw = channel.rawId;
    if (raw.startsWith('xt_vod_') || raw.startsWith('xt_ep_')) return true;
    return (raw.startsWith('arc_vod_') || raw.startsWith('arc_ep_')) &&
        channel.imdbId != null;
  }

  static final _episodeRe = RegExp(r'^S(\d+)E(\d+)');

  /// The Stremio id for [channel]: "tt123" (movie) or "tt123:1:2" (episode),
  /// with what it was matched to. [sureOnly]: nothing for a title only
  /// guessed by name ([_searchImdb]).
  Future<({String type, String id, String matched})?> _stremioId(
      Channel channel,
      {required bool sureOnly}) async {
    final hub = channel.imdbId;
    if (hub != null) {
      // Media Hub: the id is known, no title search. Episodes are named
      // "S01E02 - Title" (ArchiveService.channelFor).
      if (!channel.rawId.startsWith('arc_ep_')) {
        return (type: 'movie', id: hub, matched: hub);
      }
      final m = _episodeRe.firstMatch(channel.name);
      if (m == null) return null;
      return (
        type: 'series',
        id: '$hub:${int.parse(m.group(1)!)}:${int.parse(m.group(2)!)}',
        matched: hub
      );
    }
    final isEpisode = channel.rawId.startsWith('xt_ep_');
    final source = isEpisode ? channel.group : channel.name;
    final parts = searchTitleParts(source);
    final title = parts.title
        .replaceFirst(RegExp(r'^(4K|UHD|HD|FHD)\s+', caseSensitive: false), '')
        .trim();
    if (title.isEmpty) return null;
    final type = isEpisode ? 'series' : 'movie';
    final match = _imdbCache.containsKey(channel.id)
        ? _imdbCache[channel.id]
        : _imdbCache[channel.id] = await _searchImdb(type, title, parts.year);
    if (match == null || (sureOnly && !match.sure)) return null;
    final imdb = match.id;
    if (!isEpisode) return (type: type, id: imdb, matched: match.matched);
    final m = _episodeRe.firstMatch(channel.name);
    if (m == null) return null;
    return (
      type: type,
      id: '$imdb:${int.parse(m.group(1)!)}:${int.parse(m.group(2)!)}',
      matched: match.matched
    );
  }

  /// Cinemeta's title for a provider name. Sure = the same name and, when
  /// the provider's name has a year, at most one year off: only that is
  /// fetched without the viewer asking (GitHub #47: "Stop That Noise" from
  /// 1935 got the subtitles of "Stop! That! Train!"). Else the best guess:
  /// the same name, or the first result.
  Future<_ImdbMatch?> _searchImdb(String type, String title, int? year) async {
    try {
      final uri = Uri.parse('$_cinemeta/catalog/$type/top/search='
          '${Uri.encodeComponent(title)}.json');
      final r = await http.get(uri).timeout(_timeout);
      if (r.statusCode != 200) return null;
      final metas =
          ((jsonDecode(utf8.decode(r.bodyBytes)) as Map)['metas'] as List? ??
              const []);
      final want = TitleSearch.key(title);
      int? yearOf(Map m) => int.tryParse(RegExp(r'\d{4}')
              .stringMatch('${m['releaseInfo'] ?? m['year'] ?? ''}') ??
          '');
      Map? pick;
      Map? sameName;
      var off = 2;
      for (final m in metas.whereType<Map>()) {
        if (want.isEmpty || TitleSearch.key('${m['name']}') != want) continue;
        sameName ??= m;
        final released = yearOf(m);
        final distance = year == null
            ? 0
            : released == null
                ? 2
                : (released - year).abs();
        // The closest year wins, the first of equals.
        if (distance < off) {
          pick = m;
          off = distance;
        }
      }
      final sure = pick != null;
      pick ??= sameName ?? metas.whereType<Map>().firstOrNull;
      final id = pick?['id']?.toString();
      if (id == null || !id.startsWith('tt')) return null;
      final released = yearOf(pick!);
      return (
        id: id,
        matched: '${pick['name']}${released == null ? '' : ' ($released)'}',
        sure: sure
      );
    } catch (_) {
      return null;
    }
  }

  /// Every enabled add-on's subtitles for [channel], the app language
  /// first, then English, then the rest by language. [sureOnly] (anything
  /// picked for the viewer): add-ons are only asked for a sure title; the
  /// list the viewer picks from keeps the loose match.
  Future<List<OnlineSubtitle>> search(Channel channel,
      {bool sureOnly = false}) async {
    final supplied = [
      for (final s in channel.subtitles)
        OnlineSubtitle(
            url: s.url,
            lang: s.language,
            addonName: tr('Current stream'),
            fileName: s.name)
    ];
    // App Store builds: no subtitle add-ons ([kAppStoreBinary]).
    if (kAppStoreBinary || !supports(channel)) return supplied;
    final enabled = addons.where((a) => a.enabled).toList();
    if (enabled.isEmpty) return supplied;
    final target = await _stremioId(channel, sureOnly: sureOnly);
    if (target == null) return supplied;
    final results = <OnlineSubtitle>[...supplied];
    await Future.wait(enabled.map((a) async {
      try {
        final r = await http
            .get(Uri.parse(
                '${a.baseUrl}/subtitles/${target.type}/${target.id}.json'))
            .timeout(_timeout);
        if (r.statusCode != 200) return;
        final list = ((jsonDecode(utf8.decode(r.bodyBytes)) as Map)['subtitles']
                as List? ??
            const []);
        for (final s in list.whereType<Map>()) {
          final url = s['url']?.toString();
          if (url == null || url.isEmpty) continue;
          results.add(OnlineSubtitle(
            url: url,
            lang: s['lang']?.toString() ?? 'und',
            addonName: a.name,
            fileName: s['subtitleFileName']?.toString(),
            matched: target.matched,
          ));
        }
      } catch (_) {
        // One add-on down shouldn't hide the others' results.
      }
    }));
    int rank(OnlineSubtitle s) {
      final l = _twoLetter(s.lang);
      if (l == L10n.code) return 0;
      if (l == 'en') return 1;
      return 2;
    }

    results.sort((a, b) {
      final r = rank(a).compareTo(rank(b));
      return r != 0 ? r : a.lang.compareTo(b.lang);
    });
    return results;
  }

  /// "fre"/"fra" → "fr" for ranking; other codes pass through.
  static String _twoLetter(String code) =>
      const {
        'eng': 'en',
        'fre': 'fr',
        'fra': 'fr',
        'spa': 'es',
        'ita': 'it',
      }[code] ??
      code;

  /// The subtitle file's text (SRT or WebVTT).
  static Future<String> download(OnlineSubtitle s,
      {bool automatic = true}) async {
    final r = await http.get(Uri.parse(s.url)).timeout(_timeout);
    if (r.statusCode != 200) {
      throw http.ClientException('HTTP ${r.statusCode}', Uri.parse(s.url));
    }
    var text = utf8.decode(r.bodyBytes, allowMalformed: true);
    if (text.startsWith('﻿')) text = text.substring(1);
    debugPrint('Subtitles: online ${s.lang} from ${s.addonName}, '
        '${automatic ? 'automatic' : 'chosen'}, '
        '${s.matched == null ? "the stream's own" : 'matched ${s.matched}'}');
    return text;
  }
}

typedef _ImdbMatch = ({String id, String matched, bool sure});
