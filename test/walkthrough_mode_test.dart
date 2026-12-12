// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/archive_models.dart';
import 'package:nox_iptv/models/playlist_profile.dart';
import 'package:nox_iptv/screens/walkthrough/steps/mode_steps.dart';
import 'package:nox_iptv/screens/walkthrough/steps/music_steps.dart';
import 'package:nox_iptv/screens/walkthrough/walkthrough_coach.dart';
import 'package:nox_iptv/screens/walkthrough/walkthrough_step.dart';
import 'package:nox_iptv/screens/walkthrough/walkthrough_steps.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/archive_cache.dart';
import 'package:nox_iptv/services/archive_service.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/parental_pin.dart';
import 'package:nox_iptv/services/playback_service.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/services/viewer_profile_service.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'walkthrough_fake_host.dart';

/// The walkthrough's Basic / Advanced page (owner, 2026-12-12: "add the
/// Minimalist option during the setup walkthrough ... Your typical basic
/// IPTV player and the Advance option ... the Universal Media player").

class _Playlists extends PlaylistManager {
  _Playlists(StorageService storage) : super(storage, CatalogDatabase());

  @override
  List<PlaylistProfile> get profiles => [
        PlaylistProfile(
            id: 'p1',
            name: 'p1',
            mode: 'm3u',
            sortOrder: 0,
            createdAt: DateTime(2026)),
      ];
}

class _NoCache extends ArchiveCache {
  @override
  Future<List<ArchiveMeta>> read(
          String sourceKey, ArchiveCatalog catalog) async =>
      const [];
  @override
  Future<DateTime?> fetchedAt(String sourceKey, ArchiveCatalog catalog) async =>
      null;
  @override
  Future<void> write(String sourceKey, ArchiveCatalog catalog,
      List<ArchiveMeta> items) async {}
}

/// The pages Basic leaves out: what Minimalist hides.
const _basicLeavesOut = {
  'profile_ask',
  'profile',
  'profile_kids',
  'startup',
  'sports_leagues',
  'sports_open',
  'sports_teams',
  'hub_intro',
  'hub_sources',
  'music',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late StorageService storage;
  late AppPreferences prefs;
  late _Playlists playlists;
  late EpgService epg;
  late PlaybackService playback;
  late ViewerProfileService viewers;
  late ArchiveService archive;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    storage = StorageService();
    await storage.init();
    prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = true;
    playlists = _Playlists(storage);
    epg = EpgService(storage);
    playback = PlaybackService(storage, playlists);
    viewers = ViewerProfileService(storage, playlists, playback);
    archive = ArchiveService(storage, cache: _NoCache());
    MusicStep.debugSupported = true;
    ModeStep.debugMusic = true;
    addTearDown(() {
      MusicStep.debugSupported = null;
      ModeStep.debugMusic = null;
      debugWalkthroughAppleTv = null;
    });
  });

  Widget Function(Widget) providers() => (app) => MultiProvider(
        providers: [
          Provider<StorageService>.value(value: storage),
          ChangeNotifierProvider<AppPreferences>.value(value: prefs),
          ChangeNotifierProvider<PlaylistManager>.value(value: playlists),
          ChangeNotifierProvider<EpgService>.value(value: epg),
          ChangeNotifierProvider<PlaybackService>.value(value: playback),
          ChangeNotifierProvider<ViewerProfileService>.value(value: viewers),
          ChangeNotifierProvider<ArchiveService>.value(value: archive),
          Provider<ParentalPin>(create: (_) => ParentalPin(storage)),
        ],
        child: app,
      );

  Future<FakeWalkthroughHost> show(WidgetTester tester,
      {Size size = walkthroughTvSize, Map<String, Object?>? answers}) async {
    final host = FakeWalkthroughHost(answers);
    await pumpWalkthroughStep(tester, const ModeStep(), host,
        size: size, wrap: providers());
    return host;
  }

  /// Which of the app's pages show now, with [answers] (the profile page's
  /// Yes taken, so the profile section is in play).
  List<String> shown(WidgetTester tester) {
    final context = tester.element(find.byType(ModeChoiceCard).first);
    final answers = WalkthroughAnswers({WalkthroughAnswers.setupProfile: true});
    return [
      for (final step in walkthroughSteps())
        if (step.available(context, answers)) step.id
    ];
  }

  String? focused() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    return ctx?.findAncestorWidgetOfExactType<ModeChoiceCard>()?.title;
  }

  testWidgets('right after Welcome, in the start section', (tester) async {
    final ids = [for (final s in walkthroughSteps()) s.id];
    expect(ids.indexOf('mode'), ids.indexOf('welcome') + 1);
    expect(const ModeStep().section, 'start');
  });

  testWidgets('Basic turns Minimalist on and goes on', (tester) async {
    final host = await show(tester);
    await tester.tap(find.byKey(const ValueKey('walkthrough-mode-basic')));
    await tester.pumpAndSettle();
    expect(prefs.minimalist, isTrue);
    expect(prefs.hideHome, isTrue);
    expect(prefs.hideArchive, isTrue);
    expect(prefs.hideSportsTrak, isTrue);
    expect(host.calls, ['next']);
  });

  testWidgets('Advanced turns it back off (and does nothing when off)',
      (tester) async {
    await prefs.setMinimalist(true);
    final host = await show(tester);
    await tester.tap(find.byKey(const ValueKey('walkthrough-mode-advanced')));
    await tester.pumpAndSettle();
    expect(prefs.minimalist, isFalse);
    expect(prefs.hideHome, isFalse);
    expect(prefs.hideArchive, isFalse);
    expect(host.calls, ['next']);
    await tester.tap(find.byKey(const ValueKey('walkthrough-mode-advanced')));
    await tester.pumpAndSettle();
    expect(prefs.minimalist, isFalse);
    expect(host.calls, ['next', 'next']);
  });

  testWidgets(
      'Basic leaves out the pages about what it hides; Advanced keeps '
      'every page', (tester) async {
    await show(tester);
    final advanced = shown(tester);
    for (final id in _basicLeavesOut) {
      expect(advanced, contains(id), reason: id);
    }
    await prefs.setMinimalist(true);
    await tester.pumpAndSettle();
    final basic = shown(tester);
    for (final id in _basicLeavesOut) {
      expect(basic, isNot(contains(id)), reason: id);
    }
    // The rest stays: playlist, guide, look, devices, finish.
    for (final id in ['welcome', 'mode', 'playlist', 'look_colour', 'finish']) {
      expect(basic, contains(id));
    }
    expect(basic.length, advanced.length - _basicLeavesOut.length);
    // ignore: avoid_print
    print('VALUE pages advanced=${advanced.length} basic=${basic.length}');
    // Back to Advanced: every page again.
    await prefs.setMinimalist(false);
    await tester.pumpAndSettle();
    expect(shown(tester), advanced);
  });

  testWidgets('the home pages follow too (Open on Home)', (tester) async {
    await show(tester);
    final context = tester.element(find.byType(ModeChoiceCard).first);
    final answers = WalkthroughAnswers({
      WalkthroughAnswers.setupProfile: true,
      WalkthroughAnswers.startSection: 'home',
    });
    final home = [
      for (final s in walkthroughSteps())
        if (s.section == 'home') s
    ];
    expect(home.map((s) => s.id), ['home_rows', 'home_wallpaper']);
    expect(home.every((s) => s.available(context, answers)), isTrue);
    await prefs.setMinimalist(true);
    expect(home.any((s) => s.available(context, answers)), isFalse);
  });

  testWidgets(
      'Advanced has the remote first; Left / Right between the '
      'cards, OK picks', (tester) async {
    final host = await show(tester);
    expect(focused(), 'Advanced');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(focused(), 'Basic');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(focused(), 'Advanced');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(prefs.minimalist, isTrue);
    expect(host.calls, ['next']);
  });

  testWidgets('back on the page: the choice made shows and has the remote',
      (tester) async {
    await prefs.setMinimalist(true);
    await show(tester);
    expect(focused(), 'Basic');
    final basic = tester.widget<ModeChoiceCard>(
        find.byKey(const ValueKey('walkthrough-mode-basic')));
    final advanced = tester.widget<ModeChoiceCard>(
        find.byKey(const ValueKey('walkthrough-mode-advanced')));
    expect(basic.selected, isTrue);
    expect(advanced.selected, isFalse);
  });

  testWidgets('says what each one is, and where to switch later',
      (tester) async {
    await show(tester);
    expect(find.text('Your typical basic IPTV player'), findsOneWidget);
    expect(find.text('The Universal Media Player'), findsOneWidget);
    expect(
        find.text('You can switch any time in '
            'Settings > Appearance > Look > Minimalist.'),
        findsOneWidget);
    expect(find.textContaining('V-Musik'), findsNWidgets(2));
  });

  testWidgets('no V-Musik named where it doesn\'t exist (Apple)',
      (tester) async {
    ModeStep.debugMusic = false;
    await show(tester);
    expect(find.textContaining('V-Musik'), findsNothing);
    final words = RegExp(r'torrent|debrid|usenet|add-on|youtube|spotify',
        caseSensitive: false);
    for (final line in [
      ...ModeStep.basicLines(),
      ...ModeStep.advancedLines(),
    ]) {
      expect(words.hasMatch(line), isFalse, reason: line);
    }
  });

  for (final (name, size, appleTv) in [
    ('960x540 TV', walkthroughTvSize, false),
    ('a phone', walkthroughPhoneSize, false),
    ('Apple TV margins', walkthroughTvSize, true),
    ('a phone on its side', const Size(640, 360), false),
  ]) {
    testWidgets('fits $name with no overflow', (tester) async {
      debugWalkthroughAppleTv = appleTv;
      prefs.isTelevision = size == walkthroughTvSize;
      await show(tester, size: size);
      expect(tester.takeException(), isNull);
      expect(focused(), 'Advanced');
      final basic =
          tester.getRect(find.byKey(const ValueKey('walkthrough-mode-basic')));
      final advanced = tester
          .getRect(find.byKey(const ValueKey('walkthrough-mode-advanced')));
      // Side by side on a TV, stacked on a phone (either way up).
      if (size.width >= 900) {
        expect(basic.top, closeTo(advanced.top, 0.5));
        expect(basic.right, lessThan(advanced.left));
      } else {
        expect(basic.bottom, lessThan(advanced.top));
      }
    });
  }
}
