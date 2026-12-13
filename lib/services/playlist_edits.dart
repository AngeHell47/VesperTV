import 'dart:convert';

import '../models/channel.dart';
import '../utils/channel_name_matching.dart';
import 'channel_copy_fallback.dart';

/// One playlist editor rule, re-applied on every content update (see
/// `dev-notes/iptv-editor-plan.md`).
///
/// * `replace`: find -> replace in the channel name ([field] 'name') or
///   the live group's title ([field] 'group', Discord 2026-12-03: "get rid
///   of USA prefix from my groups without doing each one by one"; see
///   [PlaylistEdits.ruleGroupTitle]).
/// * `hide`: hide every live channel whose name/group matches [find] (the
///   provider's group title).
class EditRule {
  EditRule({
    required this.type,
    required this.find,
    this.replace = '',
    this.regex = false,
    this.field = 'name',
    this.enabled = true,
  });

  final String type;
  final String find;
  final String replace;
  final bool regex;
  final String field;
  final bool enabled;

  RegExp? _compiled;
  bool _invalid = false;

  /// Null for an empty or broken pattern (a typo in a regex never hides or
  /// renames everything).
  RegExp? get pattern {
    if (_compiled != null || _invalid) return _compiled;
    if (find.isEmpty) {
      _invalid = true;
      return null;
    }
    try {
      _compiled = RegExp(regex ? find : RegExp.escape(find),
          caseSensitive: false, unicode: true);
    } catch (_) {
      _invalid = true;
    }
    return _compiled;
  }

  bool matches(Channel c) {
    final p = pattern;
    if (p == null) return false;
    return p.hasMatch(field == 'group' ? c.group : c.sourceName);
  }

  Map<String, dynamic> toJson() => {
        'type': type,
        'find': find,
        if (replace.isNotEmpty) 'replace': replace,
        if (regex) 'regex': true,
        if (field != 'name') 'field': field,
        if (!enabled) 'enabled': false,
      };

  static EditRule? fromJson(Object? json) {
    if (json is! Map) return null;
    final type = json['type'];
    final find = json['find'];
    if (type is! String || find is! String) return null;
    if (type != 'replace' && type != 'hide') return null;
    final field = json['field'];
    return EditRule(
      type: type,
      find: find.length > 300 ? find.substring(0, 300) : find,
      replace: (json['replace'] as String?) ?? '',
      regex: json['regex'] == true,
      field: field == 'group' ? 'group' : 'name',
      enabled: json['enabled'] != false,
    );
  }
}

/// What a stream test (or real playback) measured for one channel.
class ProbeResult {
  ProbeResult({
    required this.ok,
    required this.at,
    this.height,
    this.width,
    this.fps,
    this.codec,
    this.error,
    this.audioLayout,
    this.audioCodec,
    this.audioChannels,
  });

  final bool ok;
  final DateTime at;
  final int? height;
  final int? width;
  final double? fps;
  final String? codec;
  final String? error;

  /// The richest audio track the stream test found (Discord, 2026-11-19:
  /// "sort results with 5.1 preferred over 2.0"): `5.1`, `2.0`...,
  /// `AC-3` / `E-AC-3` / `AAC` / `MP2`..., and the speaker count with the
  /// LFE (6 for 5.1). Null when not measured (the players record only the
  /// picture size).
  final String? audioLayout;
  final String? audioCodec;
  final int? audioChannels;

  /// This result with what it didn't measure taken from [older] (the
  /// full-screen player records only the picture size, which used to wipe
  /// a stream test's frame rate, codec and audio).
  ProbeResult fillFrom(ProbeResult older) => !ok || !older.ok
      ? this
      : ProbeResult(
          ok: true,
          at: at,
          height: height ?? older.height,
          width: width ?? older.width,
          fps: fps ?? older.fps,
          codec: codec ?? older.codec,
          audioLayout: audioLayout ?? older.audioLayout,
          audioCodec: audioCodec ?? older.audioCodec,
          audioChannels: audioChannels ?? older.audioChannels,
        );

  static const staleAfter = Duration(days: 30);
  bool get isStale => DateTime.now().difference(at) > staleAfter;

  /// "1080p 50fps H.264 · 5.1 AC-3", "dead (HTTP 404)".
  String get label {
    if (!ok) return error == null ? 'dead' : 'dead ($error)';
    final video = [
      if (height != null) height! >= 2000 ? '4K' : '${height}p',
      if (fps != null) '${fps!.round()}fps',
      if (codec != null) codec!,
    ].join(' ');
    final audio = [
      if (audioLayout != null) audioLayout!,
      if (audioCodec != null) audioCodec!,
    ].join(' ');
    if (video.isEmpty && audio.isEmpty) return 'works';
    return [if (video.isNotEmpty) video, if (audio.isNotEmpty) audio]
        .join(' · ');
  }

  Map<String, dynamic> toJson() => {
        'ok': ok,
        'at': at.millisecondsSinceEpoch,
        if (height != null) 'h': height,
        if (width != null) 'w': width,
        if (fps != null) 'fps': fps,
        if (codec != null) 'codec': codec,
        if (error != null) 'err': error,
        if (audioLayout != null) 'al': audioLayout,
        if (audioCodec != null) 'acd': audioCodec,
        if (audioChannels != null) 'ach': audioChannels,
      };

  static ProbeResult? fromJson(Object? json) {
    if (json is! Map || json['at'] is! int) return null;
    return ProbeResult(
      ok: json['ok'] == true,
      at: DateTime.fromMillisecondsSinceEpoch(json['at'] as int),
      height: (json['h'] as num?)?.toInt(),
      width: (json['w'] as num?)?.toInt(),
      fps: (json['fps'] as num?)?.toDouble(),
      codec: json['codec'] as String?,
      error: json['err'] as String?,
      audioLayout: json['al'] as String?,
      audioCodec: json['acd'] as String?,
      audioChannels: (json['ach'] as num?)?.toInt(),
    );
  }
}

/// A playlist's editor layer: never rewrites the provider's data, only
/// stamps display overrides and computes which live channels to hide.
/// Keyed by `Channel.rawId` (stable across content updates; made unique by
/// `Channel.withUniqueIds`). Stored per playlist and per viewer.
class PlaylistEdits {
  PlaylistEdits({
    Map<String, String>? names,
    Map<String, String>? logos,
    Map<String, int>? numbers,
    Set<String>? hidden,
    Set<String>? shown,
    Map<String, List<String>>? fallbacks,
    List<EditRule>? rules,
    Map<String, ProbeResult>? probes,
    Map<String, String>? groupNames,
    Map<String, String>? vodGroupNames,
    Map<String, String>? seriesGroupNames,
    this.hideLowerCopies = false,
    this.hideSeparators = false,
  })  : names = names ?? {},
        logos = logos ?? {},
        numbers = numbers ?? {},
        hidden = hidden ?? {},
        shown = shown ?? {},
        fallbacks = fallbacks ?? {},
        rules = rules ?? [],
        probes = probes ?? {},
        groupNames = groupNames ?? {},
        vodGroupNames = vodGroupNames ?? {},
        seriesGroupNames = seriesGroupNames ?? {};

  /// Live group renames: provider title -> shown title. Several provider
  /// groups with the same new title are merged into one group. A name
  /// given here wins over the group rename rules ([ruleGroupTitle]); a
  /// title mapped to itself keeps the provider's name despite a rule.
  final Map<String, String> groupNames;

  /// Movies / TV Shows category renames: provider name -> name shown
  /// (hold OK > Rename…, the editor's Groups tab). Display only, one tab
  /// each: the category keeps its own name for everything stored under it
  /// (hidden, order, star, colour, PIN lock) and for the provider.
  final Map<String, String> vodGroupNames;
  final Map<String, String> seriesGroupNames;

  /// The renames of [type] ('vod', 'series'), else null.
  Map<String, String>? categoryNames(String type) => switch (type) {
        'vod' => vodGroupNames,
        'series' => seriesGroupNames,
        _ => null,
      };

  /// The name shown for Movies / TV Shows category [title] of [type], or
  /// null for the provider's own.
  String? categoryLabel(String type, String title) =>
      categoryNames(type)?[title];

  /// The live group title shown for the provider's [title].
  String groupTitle(String title) => groupNames[title] ?? ruleGroupTitle(title);

  /// Whether any live group can show under another title than the
  /// provider's (a rename, a merge or a group rename rule).
  bool get renamesGroups => groupNames.isNotEmpty || _groupRules.isNotEmpty;

  /// The provider's live group [title] after the enabled replace rules
  /// with [EditRule.field] 'group', in order; spaces tidied; a rule that
  /// would leave nothing keeps the title. Remembered per title: called for
  /// every live channel on each recount.
  String ruleGroupTitle(String title) {
    final rules = _groupRules;
    if (rules.isEmpty) return title;
    return _ruleTitles[title] ??= () {
      var out = title;
      for (final r in rules) {
        try {
          out = out.replaceAll(r.pattern!, r.replace);
        } catch (_) {}
      }
      out = out.replaceAll(_spaces, ' ').trim();
      return out.isEmpty ? title : out;
    }();
  }

  // Rules are only added / removed on a copy before it is saved; the
  // length check also catches a change made in place.
  List<EditRule>? _groupRulesCache;
  int _groupRulesSeen = -1;
  final Map<String, String> _ruleTitles = {};
  List<EditRule> get _groupRules {
    if (_groupRulesCache == null || _groupRulesSeen != rules.length) {
      _groupRulesSeen = rules.length;
      _ruleTitles.clear();
      _groupRulesCache = [
        for (final r in rules)
          if (r.enabled &&
              r.type == 'replace' &&
              r.field == 'group' &&
              r.pattern != null)
            r
      ];
    }
    return _groupRulesCache!;
  }

  /// rawId -> display name.
  final Map<String, String> names;

  /// rawId -> logo URL.
  final Map<String, String> logos;

  /// rawId -> the channel number shown and typed instead of the provider's
  /// (di5cord20, Discord 2026-12-11: "override or create custom channel
  /// numbers", a group laid out like his cable lineup). 1 to [maxNumber].
  final Map<String, int> numbers;

  /// The remote's number box takes 6 digits (`ChannelNumberKeys`).
  static const maxNumber = 999999;

  /// A channel number from the editor page: a whole number 1 to
  /// [maxNumber], given as a number or as text; anything else is null.
  static int? numberOf(Object? v) {
    final n = v is int
        ? v
        : v is num && v == v.roundToDouble()
            ? v.toInt()
            : v is String
                ? int.tryParse(v.trim())
                : null;
    return n != null && n >= 1 && n <= maxNumber ? n : null;
  }

  /// Hidden by hand in the editor (separate from the TV's own Hide
  /// channel list, which stays as it always was).
  final Set<String> hidden;

  /// Always shown, whatever a rule or Collapse copies says.
  final Set<String> shown;

  /// rawId -> ordered composite ids (`playlistId::rawId`) to try when this
  /// channel fails, before its automatic copies.
  final Map<String, List<String>> fallbacks;

  final List<EditRule> rules;
  final Map<String, ProbeResult> probes;

  /// Hide the lower-quality copies of a channel (they stay as automatic
  /// fallbacks).
  bool hideLowerCopies;

  /// Hide `##### SPORTS #####`-style divider rows.
  bool hideSeparators;

  bool get isEmpty =>
      names.isEmpty &&
      groupNames.isEmpty &&
      vodGroupNames.isEmpty &&
      seriesGroupNames.isEmpty &&
      logos.isEmpty &&
      numbers.isEmpty &&
      hidden.isEmpty &&
      rules.isEmpty &&
      fallbacks.isEmpty &&
      !hideLowerCopies &&
      !hideSeparators;

  static final _separator = RegExp(
      r'^\s*[#=*~•_\-|+]{3,}|[#=*~•_\-|+]{3,}\s*$|^[^\p{L}\p{N}]*$',
      unicode: true);

  static bool isSeparator(Channel c) => _separator.hasMatch(c.sourceName);

  static final _spaces = RegExp(r'\s{2,}');

  /// The name after the replace rules (manual names win in [apply]).
  String ruleName(Channel c) {
    var name = c.sourceName;
    for (final r in rules) {
      if (!r.enabled || r.type != 'replace' || r.field != 'name') continue;
      final p = r.pattern;
      if (p == null) continue;
      try {
        name = name.replaceAll(p, r.replace);
      } catch (_) {}
    }
    name = name.replaceAll(_spaces, ' ').trim();
    return name.isEmpty ? c.sourceName : name;
  }

  /// Higher = better copy: measured height first, then the name label.
  /// A copy measured dead ranks below everything.
  int copyRank(Channel c) {
    final probe = probes[c.rawId];
    if (probe != null && !probe.isStale) {
      if (!probe.ok) return -10;
      final h = probe.height;
      if (h != null) {
        if (h >= 2000) return 5;
        if (h >= 1000) return 4;
        if (h >= 700) return 3;
        return 1;
      }
    }
    return ChannelCopyFallback.qualityRank(c.sourceName);
  }

  /// Within one [copyRank]: the measured frame rate, rounded (50 above 25,
  /// clayts450 on Discord, 2026-11-21: "1080/50 ranked higher than
  /// 1080/25"); 0 = not measured. Orders copies only, like [audioRank].
  int fpsRank(Channel c) {
    final probe = probes[c.rawId];
    if (probe == null || probe.isStale || !probe.ok) return 0;
    final fps = probe.fps;
    return fps == null || fps <= 0 ? 0 : fps.round();
  }

  /// Within one [copyRank] and [fpsRank]: 2 = 5.1 or more measured, 1 =
  /// fewer or not measured. Orders copies (5.1 above 2.0, Discord 2026-11-19); never
  /// hides one ([apply] keeps using [copyRank]).
  int audioRank(Channel c) {
    final probe = probes[c.rawId];
    if (probe == null || probe.isStale || !probe.ok) return 1;
    return (probe.audioChannels ?? 0) >= 6 ? 2 : 1;
  }

  /// Stamps [Channel.nameOverride]/[Channel.logoOverride] on [live] and
  /// returns the rawIds the editor hides.
  ///
  /// [inHiddenGroup]: the channel's group is hidden by the viewer. Hide
  /// lower-quality copies then ranks only the copies in shown groups (the
  /// best of those stays listed); copies in hidden groups are left as they
  /// are. di5cord20 (LOG-MDBZMR, Windows 1247): with "Remove country tags"
  /// on, a UK "CNN FHD" in his hidden "UK | News" beat his shown US / CA
  /// CNN HD, which all vanished ("hidden by editor"). Every copy in a
  /// hidden group: ranked as before.
  Set<String> apply(Iterable<Channel> live,
      {bool Function(Channel c)? inHiddenGroup}) {
    final out = <String>{};
    final activeHide = [
      for (final r in rules)
        if (r.enabled && r.type == 'hide' && r.pattern != null) r
    ];
    final hasRename =
        rules.any((r) => r.enabled && r.type == 'replace' && r.field == 'name');
    final byCopy = <String, List<Channel>>{};
    for (final c in live) {
      final manual = names[c.rawId];
      final display = manual ?? (hasRename ? ruleName(c) : c.sourceName);
      c.nameOverride = display == c.sourceName ? null : display;
      c.logoOverride = logos[c.rawId];
      c.numberOverride = numbers[c.rawId];
      if (shown.contains(c.rawId)) continue;
      if (hidden.contains(c.rawId) ||
          (hideSeparators && isSeparator(c)) ||
          activeHide.any((r) => r.matches(c))) {
        out.add(c.rawId);
        continue;
      }
      if (hideLowerCopies) {
        // The name the viewer sees: renaming `UK| NOW: Sky Sports PL` and
        // `VIP: Sky Sports PL HD` alike makes them copies of one channel
        // (Discord, 2026-11-05). Quality still comes from the source name.
        final key = channelCopyKey(display);
        if (key.isNotEmpty) (byCopy[key] ??= []).add(c);
      }
    }
    for (final all in byCopy.values) {
      if (all.length < 2) continue;
      var copies = all;
      if (inHiddenGroup != null) {
        final shownCopies = [
          for (final c in all)
            if (!inHiddenGroup(c)) c
        ];
        if (shownCopies.isNotEmpty) copies = shownCopies;
      }
      if (copies.length < 2) continue;
      final ranks = [for (final c in copies) copyRank(c)];
      var best = -100;
      for (final r in ranks) {
        if (r > best) best = r;
      }
      for (var i = 0; i < copies.length; i++) {
        if (ranks[i] < best) out.add(copies[i].rawId);
      }
    }
    return out;
  }

  Map<String, dynamic> toJson() => {
        if (names.isNotEmpty) 'names': names,
        if (groupNames.isNotEmpty) 'groupNames': groupNames,
        if (vodGroupNames.isNotEmpty) 'vodGroupNames': vodGroupNames,
        if (seriesGroupNames.isNotEmpty) 'seriesGroupNames': seriesGroupNames,
        if (logos.isNotEmpty) 'logos': logos,
        if (numbers.isNotEmpty) 'numbers': numbers,
        if (hidden.isNotEmpty) 'hidden': hidden.toList(),
        if (shown.isNotEmpty) 'shown': shown.toList(),
        if (fallbacks.isNotEmpty) 'fallbacks': fallbacks,
        if (rules.isNotEmpty) 'rules': [for (final r in rules) r.toJson()],
        if (probes.isNotEmpty)
          'probes': {for (final e in probes.entries) e.key: e.value.toJson()},
        if (hideLowerCopies) 'hideLowerCopies': true,
        if (hideSeparators) 'hideSeparators': true,
      };

  String encode() => jsonEncode(toJson());

  /// Accepts anything: a bad or foreign blob gives an empty layer, never
  /// an exception (the editor page posts this shape too).
  static PlaylistEdits fromJson(Object? json) {
    if (json is! Map) return PlaylistEdits();
    Map<String, String> strMap(Object? v, int maxLen) => {
          if (v is Map)
            for (final e in v.entries)
              if (e.key is String &&
                  e.value is String &&
                  (e.value as String).trim().isNotEmpty)
                e.key as String: _cap((e.value as String).trim(), maxLen),
        };
    Set<String> strSet(Object? v) => {
          if (v is List)
            for (final x in v)
              if (x is String) x
        };
    final fallbacks = <String, List<String>>{};
    final f = json['fallbacks'];
    if (f is Map) {
      for (final e in f.entries) {
        if (e.key is! String || e.value is! List) continue;
        final list = [
          for (final x in e.value as List)
            if (x is String && x.contains('::')) x
        ];
        if (list.isNotEmpty) {
          fallbacks[e.key as String] = list.take(10).toList();
        }
      }
    }
    final probes = <String, ProbeResult>{};
    final p = json['probes'];
    if (p is Map) {
      for (final e in p.entries) {
        if (e.key is! String) continue;
        if (ProbeResult.fromJson(e.value) case final r?) {
          probes[e.key as String] = r;
        }
      }
    }
    return PlaylistEdits(
      names: strMap(json['names'], 120),
      groupNames: strMap(json['groupNames'], 120),
      vodGroupNames: strMap(json['vodGroupNames'], 120),
      seriesGroupNames: strMap(json['seriesGroupNames'], 120),
      logos: strMap(json['logos'], 1000),
      numbers: {
        if (json['numbers'] case final Map m)
          for (final e in m.entries)
            if (e.key is String)
              if (numberOf(e.value) case final n?) e.key as String: n,
      },
      hidden: strSet(json['hidden']),
      shown: strSet(json['shown']),
      fallbacks: fallbacks,
      rules: [
        if (json['rules'] is List)
          for (final r in json['rules'] as List)
            if (EditRule.fromJson(r) case final rule?) rule
      ].take(100).toList(),
      probes: probes,
      hideLowerCopies: json['hideLowerCopies'] == true,
      hideSeparators: json['hideSeparators'] == true,
    );
  }

  static PlaylistEdits decode(String? s) {
    if (s == null || s.isEmpty) return PlaylistEdits();
    try {
      return fromJson(jsonDecode(s));
    } catch (_) {
      return PlaylistEdits();
    }
  }

  static String _cap(String s, int max) =>
      s.length > max ? s.substring(0, max) : s;
}
