// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/playlist_profile.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/playlist_edits.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/playlist_session.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// di5cord20 (#bugs-issues-report, LOG-MDBZMR, Windows 1247): Hide
/// lower-quality copies + "Remove country tags from channel names": "US:
/// CNN" and both "CA: CNN" became "CNN" and vanished from his shown News
/// group ("hidden by editor"): the copy kept was a UK "CNN FHD" in his
/// HIDDEN group "UK | News". A copy in a hidden group never competes with
/// copies in shown groups now.
class _DirStorage extends StorageService {
  _DirStorage(this.dir);
  final Directory dir;
  @override
  Future<String?> cacheFilePath(String name) async {
    final f = File('${dir.path}/$name.json');
    return await f.exists() ? f.path : null;
  }

  @override
  Future<void> writeCacheFile(String name, String content) =>
      File('${dir.path}/$name.json').writeAsString(content);
}

Channel _ch(String raw, String name, String group) => Channel(
    id: 'x::$raw',
    rawId: raw,
    playlistId: 'x',
    name: name,
    group: group,
    url: 'http://h/live/u/p/$raw.ts');

List<Channel> _his() => [
      _ch('us', 'US: CNN HD', 'News'),
      _ch('ca1', 'CA: CNN HD', 'News'),
      _ch('ca2', 'CA: CNN', 'News'),
      _ch('uk', 'UK: CNN FHD', 'UK | News'),
      _ch('bbc', 'UK: BBC News', 'UK | News'),
    ];

/// His two editor settings.
PlaylistEdits _edits() => PlaylistEdits(hideLowerCopies: true, rules: [
      // "Remove country tags from channel names" (a name rule).
      EditRule(
          type: 'replace',
          find: r'^(US|CA|UK):\s*',
          regex: true,
          field: 'name'),
    ]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final hidden = {'UK | News'};
  bool inHidden(Channel c) => hidden.contains(c.group);

  group('PlaylistEdits.apply', () {
    test('his case: the best of the shown copies stays listed', () {
      final list = _his();
      // Before: the hidden UK FHD won and hid every shown copy.
      expect(_edits().apply(list), {'us', 'ca1', 'ca2'});
      // Now: the UK copy doesn't compete; the HD copies in News stay.
      final out = _edits().apply(list, inHiddenGroup: inHidden);
      expect(out, {'ca2'}, reason: 'only the plain CA copy is lower');
      expect(out, isNot(contains('uk')), reason: 'left as it is');
      expect(list.first.nameOverride, 'CNN HD');
    });

    test('every copy in a hidden group: ranked as before', () {
      final list = [
        _ch('uk', 'UK: CNN FHD', 'UK | News'),
        _ch('uk2', 'UK: CNN HD', 'UK | News'),
      ];
      expect(_edits().apply(list, inHiddenGroup: inHidden), {'uk2'});
    });

    test('one shown copy and a hidden one: nothing hidden', () {
      final list = [
        _ch('us', 'US: CNN HD', 'News'),
        _ch('uk', 'UK: CNN FHD', 'UK | News'),
      ];
      expect(_edits().apply(list, inHiddenGroup: inHidden), isEmpty);
    });

    test('the isolate\'s test: the hidden groups, moves, renamed groups', () {
      final e = _edits()..groupNames['UK | News'] = 'UK News';
      final test = liveCopiesInHiddenGroup(e, {
        'UK News'
      }, {
        // Moved out of the hidden group (an own group): shown.
        'x::uk': 'My news',
        // Moved into it: hidden.
        'x::us': 'UK News',
      });
      expect(test(_ch('uk', 'UK: CNN FHD', 'UK | News')), isFalse);
      expect(test(_ch('us', 'US: CNN HD', 'News')), isTrue);
      expect(test(_ch('bbc', 'UK: BBC News', 'UK | News')), isTrue,
          reason: 'its group renamed by the editor');
      expect(test(_ch('ca1', 'CA: CNN HD', 'News')), isFalse);
    });
  });

  group('the session', () {
    late Directory temp;
    late PlaylistSession session;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      temp = await Directory.systemTemp.createTemp('vesper_copieshidden_');
      // Last: after the database closed.
      addTearDown(() async {
        try {
          await temp.delete(recursive: true);
        } catch (_) {}
      });
      final storage = _DirStorage(temp);
      await storage.init();
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final catalog = CatalogDatabase(databasePath: '${temp.path}/catalog.db');
      addTearDown(catalog.close);
      await storage.writeCacheFile('xtream_live_channels_x',
          jsonEncode([for (final c in _his()) c.toJson()]));
      session = PlaylistSession(
        profile: PlaylistProfile(
            id: 'x',
            name: 'X',
            mode: 'xtream',
            sortOrder: 0,
            createdAt: DateTime(2026)),
        storage: storage,
        catalogDb: catalog,
        favoriteIds: () => {},
        favoriteSeriesIds: () => {},
        isRestrictedViewer: () => false,
        onNotify: () {},
      )..edits = _edits();
    });

    test('the launch isolate gets the main thread\'s answer', () async {
      session.hiddenGroups = {...hidden};
      await session.ensureLiveChannelsLoaded();
      final expected = _edits().apply(_his(), inHiddenGroup: inHidden);
      expect(session.editHidden, expected);
      expect(session.editHidden, {'ca2'});
      // The main thread itself, on the loaded channels: the same.
      session.applyEdits();
      expect(session.editHidden, {'ca2'});
    });

    test('a hide change re-ranks the copies', () async {
      session.hiddenGroups = {...hidden};
      await session.ensureLiveChannelsLoaded();
      expect(session.editHidden, {'ca2'});
      // UK | News shown again: its FHD is the best copy.
      session.hiddenGroups = {};
      expect(session.editHidden, {'us', 'ca1', 'ca2'});
      // Hidden again: back to the shown copies.
      session.hiddenGroups = {...hidden};
      expect(session.editHidden, {'ca2'});
    });
  });

  // Julius' review: applyEdits runs in every load path, and a TV-tab
  // rebuild costs 300-850 ms on the Homatics (CLAUDE.md §10 (18)).
  test('the TV tab redraws only when the copies listed change', () async {
    SharedPreferences.setMockInitialValues({});
    final temp = await Directory.systemTemp.createTemp('vesper_copiessig_');
    addTearDown(() async {
      try {
        await temp.delete(recursive: true);
      } catch (_) {}
    });
    final file = File('${temp.path}/list.m3u');
    await file.writeAsString([
      '#EXTM3U',
      for (final c in _his()) ...[
        '#EXTINF:-1 tvg-id="${c.rawId}" group-title="${c.group}",${c.name}',
        'http://x/${c.rawId}.ts',
      ],
      '',
    ].join('\n'));
    final storage = _DirStorage(temp);
    await storage.init();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final catalog = CatalogDatabase(databasePath: '${temp.path}/catalog.db');
    addTearDown(catalog.close);
    final manager = PlaylistManager(storage, catalog);
    addTearDown(manager.dispose);
    await manager.addPlaylist(PlaylistProfile(
        id: 'p',
        name: 'Home',
        mode: 'm3u',
        m3uUrl: Uri.file(file.path).toString(),
        sortOrder: 0,
        createdAt: DateTime(2026)));
    await manager.loadPlaylist('p');
    final s = manager.editorSession('p')!;
    s.edits = _edits();
    // As the TV hides a group (it notifies: the signature is worked out
    // once per notify).
    await manager.setGroupHidden('p', 'UK | News', true);
    expect(s.editHidden, hasLength(1));
    final version = s.editHiddenVersion;
    final before = manager.liveViewSignature();

    // The same edits again (every load path does it), then a notify that
    // changes nothing: no redraw.
    s.applyEdits();
    s.applyEdits();
    await manager.setGroupHidden('p', 'UK | News', true);
    expect(s.editHiddenVersion, version);
    expect(manager.liveViewSignature(), before);

    // A hide that re-ranks: the UK FHD now wins, the copies listed change.
    await manager.setGroupHidden('p', 'UK | News', false);
    expect(s.editHidden, hasLength(3));
    expect(s.editHiddenVersion, greaterThan(version));
    expect(manager.liveViewSignature(), isNot(before));
  });
}
