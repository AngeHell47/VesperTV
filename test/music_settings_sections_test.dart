// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:convert';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/screens/music/music_glass_screen.dart';
import 'package:nox_iptv/screens/music/music_settings_parts.dart';
import 'package:nox_iptv/screens/music/music_settings_screen.dart';
import 'package:nox_iptv/screens/music/music_storage_screen.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/music/music_library.dart';
import 'package:nox_iptv/services/music/music_look.dart';
import 'package:nox_iptv/services/music/music_models.dart';
import 'package:nox_iptv/services/music/music_player.dart';
import 'package:nox_iptv/services/music/music_sound.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/widgets/phone_pill_bar.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// V-Musik settings in sections (owner, 2026-12-05, with a music app's
/// settings: "have dedicated sections for settings instead of a plain list
/// we have now"), the Look page's glass and the Storage page.
void main() {
  late StorageService storage;
  late AppPreferences prefs;

  Future<void> setUpApp({bool tv = false}) async {
    SharedPreferences.setMockInitialValues({});
    storage = StorageService();
    await storage.init();
    MusicLibrary.instance = MusicLibrary(storage);
    MusicPlayer.storageHook = storage;
    MusicLook.instance = MusicLook();
    // No player on the test machine: the sound settings without outputs.
    MusicSound.instance = MusicSound(
        storage: () => storage, target: () => null, supported: () => false);
    prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = tv;
  }

  tearDown(() {
    MusicLibrary.instance = null;
    MusicPlayer.storageHook = null;
    MusicPlayer.instance.debugReset();
    MusicLook.instance = MusicLook();
    MusicSound.instance = MusicSound();
    MusicSettingsCard.debugReset();
  });

  Future<void> show(WidgetTester tester, Widget page,
      {Size size = const Size(390, 844)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: prefs,
      child: MaterialApp(home: page),
    ));
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('the first page is sections, each opening its page',
      (tester) async {
    await setUpApp();
    await show(tester, const MusicSettingsScreen());
    for (final title in [
      'YouTube Music account',
      'Playback',
      'Look',
      'Import from Spotify',
      'Storage',
    ]) {
      expect(find.text(title), findsOneWidget, reason: title);
    }
    // No setting sits on the first page any more.
    expect(find.byType(Switch), findsNothing);

    await tester.tap(find.text('Playback'));
    await tester.pumpAndSettle();
    expect(find.byType(MusicPlaybackSettingsScreen), findsOneWidget);
    // Sound opens by itself; Listening opens with its header.
    expect(find.text('Same loudness for every song'), findsOneWidget);
    expect(find.text('Keep playing similar songs'), findsNothing);
    await tester.tap(find.text('Listening'));
    await tester.pumpAndSettle();
    expect(find.text('Keep playing similar songs'), findsOneWidget);
    await tester.tap(find.text('Listening'));
    await tester.pumpAndSettle();
    expect(find.text('Keep playing similar songs'), findsNothing);
  });

  testWidgets('a TV remote walks the sections and opens one', (tester) async {
    await setUpApp(tv: true);
    await show(tester, const MusicSettingsScreen(), size: const Size(960, 540));
    String? label() => FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<MusicSettingsSection>()
        ?.title;
    expect(label(), 'YouTube Music account',
        reason: 'the first one has the remote');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(label(), 'Personalize');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(label(), 'Playback');
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.byType(MusicPlaybackSettingsScreen), findsOneWidget);
    final header = FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<MusicSettingsCard>();
    expect(header?.title, 'Sound', reason: "the page's first card has it");
  });

  testWidgets('Look: the glass settings change the bars and are kept',
      (tester) async {
    await setUpApp();
    await show(tester, const MusicLookScreen());
    expect(find.byType(MusicGlassPreview), findsOneWidget);
    expect(
        find.descendant(
            of: find.byType(MusicGlassPreview),
            matching: find.byType(BackdropFilter)),
        findsNWidgets(2),
        reason: 'frosted: the mini player and the tab bar blur');

    await tester.tap(find.widgetWithText(SwitchListTile, 'Frost'));
    await tester.pumpAndSettle();
    expect(MusicLook.instance.frost, isFalse);
    expect(
        find.descendant(
            of: find.byType(MusicGlassPreview),
            matching: find.byType(BackdropFilter)),
        findsNothing,
        reason: 'solid glass: no blur');
    final saved = jsonDecode(storage.getMusicLook()!) as Map;
    expect(saved['frost'], isFalse);

    // Another look object reads what was kept.
    final again = MusicLook();
    expect(again.frost, isFalse);
    expect(again.backdrop, MusicBackdrop.cover);

    // Now playing's card starts closed on a phone (the glass comes first).
    // (The list builds what is near the screen only: scroll to it.)
    await tester.scrollUntilVisible(find.text('Now playing'), 200,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('Now playing'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Black'), 200,
        scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(find.text('Black'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Black'));
    await tester.pumpAndSettle();
    expect(MusicLook.instance.backdrop, MusicBackdrop.black);
  });

  testWidgets('Storage: what V-Musik keeps; clearing the history asks first',
      (tester) async {
    await setUpApp(tv: true);
    final library = MusicLibrary.instance!;
    await library.notePlay(const MusicTrack(
        videoId: 'v1',
        title: 'Be By You',
        artists: [MusicArtistRef('Luke Combs')]));
    await library.setLiked(
        const MusicTrack(
            videoId: 'v2',
            title: 'Fast Car',
            artists: [MusicArtistRef('Luke Combs')]),
        true);
    expect(library.plays, hasLength(1));
    await show(tester, const MusicStorageScreen(), size: const Size(960, 540));
    expect(find.textContaining('1 liked songs'), findsOneWidget);
    expect(find.textContaining('1 plays'), findsOneWidget);

    await tester.ensureVisible(find.text('Clear listening history'));
    await tester.tap(find.text('Clear listening history'));
    await tester.pumpAndSettle();
    expect(find.text('Clear listening history?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(library.plays, hasLength(1), reason: 'Cancel keeps it');

    await tester.tap(find.text('Clear listening history'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(library.plays, isEmpty);
    expect(library.liked, hasLength(1), reason: 'the library stays');
  });

  test('sizes read like a phone says them', () {
    expect(musicBytesText(0), '0 B');
    expect(musicBytesText(812 * 1024), '812 KB');
    expect(musicBytesText(36 * 1024 * 1024), '36 MB');
    expect(musicBytesText((1.2 * 1024 * 1024 * 1024).round()), '1.2 GB');
  });

  testWidgets('a pill with its own glass: frost, colour, tint, edge light',
      (tester) async {
    Future<void> pill(PillGlass glass) => tester.pumpWidget(MaterialApp(
        home: Center(
            child: SizedBox(
                width: 300,
                height: 60,
                child: PhonePillShell(glass: glass, child: const Text('x'))))));

    await pill(const PillGlass(blur: 10));
    final filter =
        tester.widget<BackdropFilter>(find.byType(BackdropFilter)).filter;
    expect(filter, ImageFilter.blur(sigmaX: 10, sigmaY: 10));

    await pill(const PillGlass(frost: false, edgeLight: false));
    expect(find.byType(BackdropFilter), findsNothing);

    const base = Color(0x800D0F13);
    expect(const PillGlass(colour: 0.5).colourOf(base).a,
        closeTo(base.a * 0.5, 0.01));
    final tinted = const PillGlass(tint: Color(0xFFFF0000)).colourOf(base);
    expect(tinted.r, greaterThan(base.r), reason: 'red mixed in');
    expect(tinted.a, closeTo(base.a, 0.01));
  });
}
