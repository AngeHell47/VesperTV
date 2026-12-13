import 'dart:convert';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/screens/music/music_glass_screen.dart';
import 'package:nox_iptv/screens/music/music_now_playing.dart';
import 'package:nox_iptv/screens/music/music_widgets.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/music/music_library.dart';
import 'package:nox_iptv/services/music/music_look.dart';
import 'package:nox_iptv/services/music/music_models.dart';
import 'package:nox_iptv/services/music/music_player.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Now playing's Album art background (owner, 2026-12-10, with a photo of
/// his Homatics: "can the album fills the screen as a backdrop").
void main() {
  late StorageService storage;
  late AppPreferences prefs;

  const song = MusicTrack(
    videoId: 'v1',
    title: 'Blinding Lights',
    artists: [MusicArtistRef('The Weeknd')],
    thumbnail: 'https://lh3.googleusercontent.com/cover=w544-h544-l90-rj',
  );

  Future<void> setUpApp({bool tv = true}) async {
    SharedPreferences.setMockInitialValues({});
    storage = StorageService();
    await storage.init();
    MusicLibrary.instance = MusicLibrary(storage);
    MusicPlayer.storageHook = storage;
    MusicLook.instance = MusicLook();
    await storage.setMusicQueue(jsonEncode({
      'songs': [song.toJson()],
      'index': 0,
      'positionMs': 0,
    }));
    MusicPlayer.instance.restore();
    prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = tv;
  }

  tearDown(() {
    MusicLibrary.instance = null;
    MusicPlayer.storageHook = null;
    MusicPlayer.instance.debugReset();
    MusicLook.instance = MusicLook();
  });

  Future<void> show(WidgetTester tester, Widget page, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ChangeNotifierProvider.value(
        value: prefs, child: MaterialApp(home: page)));
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// The backdrop picture of the page (the cover's colours: 24 px wide).
  Iterable<CachedNetworkImage> backdrops(WidgetTester tester) =>
      tester.widgetList<CachedNetworkImage>(find.byType(CachedNetworkImage));

  test('the choice is kept, and an unknown name falls back to the cover',
      () async {
    await setUpApp();
    MusicLook.instance.setBackdrop(MusicBackdrop.art);
    final saved = jsonDecode(storage.getMusicLook()!) as Map;
    expect(saved['backdrop'], 'art');
    expect(MusicLook().backdrop, MusicBackdrop.art);
    expect(MusicLook.instance.isDefault, isFalse);
    // A name from a later build (or an older one reading 'art'): the cover.
    await storage.setMusicLook(jsonEncode({'backdrop': 'hologram'}));
    expect(MusicLook().backdrop, MusicBackdrop.cover);
    await storage.setMusicLook('not json');
    expect(MusicLook().backdrop, MusicBackdrop.cover);
  });

  testWidgets('Look > Now playing offers Album art', (tester) async {
    await setUpApp(tv: false);
    await show(tester, const MusicLookScreen(), const Size(390, 844));
    await tester.scrollUntilVisible(find.text('Now playing'), 200,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('Now playing'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Album art'), 200,
        scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(find.text('Album art'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Album art'));
    await tester.pumpAndSettle();
    expect(MusicLook.instance.backdrop, MusicBackdrop.art);
  });

  group('Now playing', () {
    const tvSize = Size(1920, 1080);

    testWidgets('TV, the cover\'s colours: the square cover on the left',
        (tester) async {
      await setUpApp();
      await show(tester, const MusicNowPlaying(), tvSize);
      expect(find.byType(MusicArt), findsOneWidget);
      // The backdrop is the 24 px stretch of it.
      expect(backdrops(tester).map((i) => i.memCacheWidth), contains(24));
    });

    testWidgets('TV, Album art: no square cover; the cover fills the screen',
        (tester) async {
      await setUpApp();
      MusicLook.instance.setBackdrop(MusicBackdrop.art);
      await show(tester, const MusicNowPlaying(), tvSize);
      expect(find.byType(MusicArt), findsNothing);
      final art = backdrops(tester).single;
      expect(art.imageUrl, contains('=w1280-h1280'));
      expect(art.fit, BoxFit.cover);
      expect(art.memCacheWidth, 1920,
          reason: "the screen's width in device pixels, at most 1920");
      expect(tester.getSize(find.byType(CachedNetworkImage)), tvSize,
          reason: 'the picture fills the whole page');
      // The controls keep their place.
      expect(find.byIcon(Icons.skip_next), findsWidgets);
    });

    testWidgets('a smaller screen decodes at its own width', (tester) async {
      await setUpApp();
      MusicLook.instance.setBackdrop(MusicBackdrop.art);
      await show(tester, const MusicNowPlaying(), const Size(1280, 720));
      expect(backdrops(tester).single.memCacheWidth, 1280);
    });

    // Owner, 2026-12-12 (iPhone photo): "When art backdrop is selected the
    // album / square thing should be gone just like the TV".
    testWidgets('a phone (portrait): no square cover; the backdrop is the art',
        (tester) async {
      await setUpApp(tv: false);
      MusicLook.instance.setBackdrop(MusicBackdrop.art);
      await show(tester, const MusicNowPlaying(), const Size(390, 844));
      expect(find.byType(MusicArt), findsNothing);
      expect(backdrops(tester).first.imageUrl, contains('=w1280-h1280'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('landscape off a TV: no square cover either', (tester) async {
      await setUpApp(tv: false);
      MusicLook.instance.setBackdrop(MusicBackdrop.art);
      await show(tester, const MusicNowPlaying(), const Size(1024, 600));
      expect(find.byType(MusicArt), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
