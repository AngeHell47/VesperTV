// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/services/apple_tv_video_plane.dart';
import 'package:nox_iptv/services/desktop_mini_player.dart';
import 'package:nox_iptv/widgets/engine_switch_cover.dart';
import 'package:nox_iptv/widgets/plane_video.dart';

/// Owner, TestFlight 1278 (ESPN 4K, Automatic -> AetherEngine): "Double
/// spinner and the picture didn't freeze it shows the logo".
final _espn = Channel(
    id: 'p::espn4k',
    rawId: 'espn4k',
    playlistId: 'p',
    name: 'ESPN 4K',
    group: 'Sports',
    url: 'http://host/live/u/p/1.ts');

Future<ui.Image> _image(void Function(Canvas c) paint) async {
  final recorder = ui.PictureRecorder();
  paint(Canvas(recorder));
  return recorder.endRecording().toImage(64, 36);
}

void main() {
  Future<void> pump(WidgetTester tester, Widget cover) => tester.pumpWidget(
      MaterialApp(home: Scaffold(backgroundColor: Colors.red, body: cover)));

  testWidgets('kept on the plane: one spinner and nothing over the picture',
      (tester) async {
    await pump(tester, EngineSwitchCover(channel: _espn, heldOnPlane: true));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byKey(EngineSwitchCover.logoKey), findsNothing);
    expect(
        find.descendant(
            of: find.byType(EngineSwitchCover),
            matching: find.byType(ColoredBox)),
        findsNothing,
        reason: 'the plane shows through AetherVideo\'s hole');
    final spinner = tester.getCenter(find.byKey(EngineSwitchCover.spinnerKey));
    expect(spinner, tester.getCenter(find.byType(Scaffold)));
  });

  testWidgets('a captured picture: the picture frozen + one spinner',
      (tester) async {
    final picture = await tester.runAsync(() => _image((c) => c.drawRect(
        const Rect.fromLTWH(0, 0, 32, 36), Paint()..color = Colors.blue)));
    await pump(tester, EngineSwitchCover(channel: _espn, frozen: picture));
    expect(find.byKey(EngineSwitchCover.frozenKey), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byKey(EngineSwitchCover.logoKey), findsNothing);
    picture!.dispose();
  });

  testWidgets('no picture: the logo above one centred spinner', (tester) async {
    await pump(
        tester,
        EngineSwitchCover(
            channel: Channel(
                id: _espn.id,
                rawId: _espn.rawId,
                playlistId: 'p',
                name: _espn.name,
                group: _espn.group,
                url: _espn.url,
                logoUrl: 'http://host/espn.png')));
    await tester.pump();
    expect(find.byKey(EngineSwitchCover.logoKey), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    final screen = tester.getCenter(find.byType(Scaffold));
    expect(tester.getCenter(find.byKey(EngineSwitchCover.spinnerKey)), screen);
    expect(tester.getCenter(find.byKey(EngineSwitchCover.logoKey)).dy,
        lessThan(screen.dy - 40));
  });

  test('a blank capture (black, clear) gives the logo, a picture does not',
      () async {
    final black = await _image((c) => c.drawRect(
        const Rect.fromLTWH(0, 0, 64, 36), Paint()..color = Colors.black));
    final clear = await _image((_) {});
    final picture = await _image((c) {
      c.drawRect(const Rect.fromLTWH(0, 0, 64, 36),
          Paint()..color = const Color(0xFF101820));
      c.drawCircle(const Offset(32, 18), 12, Paint()..color = Colors.orange);
    });
    expect(await pictureLooksBlank(black), isTrue);
    expect(await pictureLooksBlank(clear), isTrue);
    expect(await pictureLooksBlank(picture), isFalse);
  });

  test('the plane keeps nothing for a player it never drew', () {
    AppleTvVideoPlane.debugReset();
    expect(AppleTvVideoPlane.holding.value, isFalse);
    // endHold with nothing held changes nothing.
    AppleTvVideoPlane.endHold('test');
    expect(AppleTvVideoPlane.holding.value, isFalse);
  });

  group('back from an AetherEngine full screen', () {
    tearDown(() => DesktopMiniPlayer.instance.clear());

    test('the guide counts the channel as playing until the preview plays', () {
      final mini = DesktopMiniPlayer.instance;
      expect(mini.returningChannel, isNull);
      mini.returningFromFullScreen(_espn);
      expect(mini.returningChannel?.id, _espn.id);
      expect(mini.takeJustMinimized(), isTrue,
          reason: 'the TV home sees a Back from full screen');
      expect(mini.takeJustMinimized(), isFalse);
    });

    test('another channel started meanwhile: the old one does not reopen', () {
      final mini = DesktopMiniPlayer.instance;
      mini.returningFromFullScreen(_espn);
      mini.clear();
      expect(mini.returningChannel, isNull);
      // playReturning is a no-op now (it would create an mpv player).
      mini.playReturning(_espn);
      expect(mini.channel.value, isNull);
    });
  });
}
