import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/services/tv_pip.dart';
import 'package:nox_iptv/widgets/card_trailer.dart';
import 'package:nox_iptv/widgets/tv_pip_panel.dart';
import 'package:video_player_hdr/video_player_hdr.dart';

/// TV PiP (owner, 2026-12-13, box 1291): "I wasn't asked which corner" and
/// "within vesper I can't find how to remove the pip and go back to full
/// screen".
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final channel = Channel(
    id: 'p::tva.ca',
    rawId: 'tva.ca',
    playlistId: 'p',
    name: 'TVA',
    group: 'Quebec',
    url: 'http://host:80/live/u/pw/41.ts',
  );

  final calls = <MethodCall>[];
  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('vespertv/floating_player'), (call) async {
      calls.add(call);
      return call.method == 'move' ? true : null;
    });
  });
  tearDown(() {
    TvPip.instance.debugDetach();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('vespertv/floating_player'), null);
  });

  group('the PiP panel', () {
    Future<Future<TvPipChoice?>> open(WidgetTester tester,
        {TvPipCorner corner = TvPipCorner.bottomRight,
        TvPipSize size = TvPipSize.medium,
        bool sound = false}) async {
      late Future<TvPipChoice?> result;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => result = showTvPipPanel(context,
                corner: corner, size: size, sound: sound),
            child: const Text('PiP'),
          ),
        ),
      ));
      await tester.tap(find.text('PiP'));
      await tester.pumpAndSettle();
      return result;
    }

    bool focused(WidgetTester tester, Key key) => tester
        .widget<InkWell>(find.descendant(
            of: find.byKey(key), matching: find.byType(InkWell)))
        .focusNode!
        .hasFocus;

    Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pump();
    }

    testWidgets('opens on the corner used last: OK twice starts it',
        (tester) async {
      final result = await open(tester, corner: TvPipCorner.topRight);
      expect(focused(tester, TvPipPanelBody.cornerKey(TvPipCorner.topRight)),
          isTrue);
      await press(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final choice = await result;
      expect(choice?.corner, TvPipCorner.topRight);
      expect(choice?.size, TvPipSize.medium);
      expect(choice?.sound, isFalse);
    });

    testWidgets('the corners are a 2x2 the remote walks', (tester) async {
      final result = await open(tester);
      await press(tester, LogicalKeyboardKey.arrowLeft);
      expect(focused(tester, TvPipPanelBody.cornerKey(TvPipCorner.bottomLeft)),
          isTrue);
      await press(tester, LogicalKeyboardKey.arrowUp);
      expect(focused(tester, TvPipPanelBody.cornerKey(TvPipCorner.topLeft)),
          isTrue);
      // The panel's edges stay.
      await press(tester, LogicalKeyboardKey.arrowUp);
      await press(tester, LogicalKeyboardKey.arrowLeft);
      expect(focused(tester, TvPipPanelBody.cornerKey(TvPipCorner.topLeft)),
          isTrue);
      await press(tester, LogicalKeyboardKey.arrowRight);
      expect(focused(tester, TvPipPanelBody.cornerKey(TvPipCorner.topRight)),
          isTrue);
      await press(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect((await result)?.corner, TvPipCorner.topRight);
    });

    testWidgets('Size and Sound under the corners, then back up to start',
        (tester) async {
      final result = await open(tester);
      // Bottom right -> L (under it) -> Sound on (under it).
      await press(tester, LogicalKeyboardKey.arrowDown);
      expect(focused(tester, TvPipPanelBody.sizeKey(TvPipSize.large)), isTrue);
      await press(tester, LogicalKeyboardKey.enter);
      await press(tester, LogicalKeyboardKey.arrowDown);
      expect(focused(tester, TvPipPanelBody.soundKey(true)), isTrue);
      await press(tester, LogicalKeyboardKey.enter);
      // Back up to the corner it came from.
      await press(tester, LogicalKeyboardKey.arrowUp);
      await press(tester, LogicalKeyboardKey.arrowUp);
      expect(focused(tester, TvPipPanelBody.cornerKey(TvPipCorner.bottomRight)),
          isTrue);
      await press(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final choice = await result;
      expect(choice?.corner, TvPipCorner.bottomRight);
      expect(choice?.size, TvPipSize.large);
      expect(choice?.sound, isTrue);
    });

    testWidgets('Back = no PiP', (tester) async {
      final result = await open(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(await result, isNull);
    });
  });

  testWidgets('the guide preview says the channel plays in PiP',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: SizedBox(width: 560, height: 315, child: TvPipPlaceholder()),
    ));
    expect(find.text('Playing in PiP'), findsOneWidget);
  });

  group('while it floats', () {
    late VideoPlayerHdrController controller;
    setUp(() {
      controller = VideoPlayerHdrController.networkUrl(
          Uri.parse('http://host:80/live/u/pw/41.ts'));
    });
    tearDown(() => controller.dispose());

    test('floats only for its own player', () {
      final other = VideoPlayerHdrController.networkUrl(
          Uri.parse('http://host:80/live/u/pw/42.ts'));
      addTearDown(other.dispose);
      expect(TvPip.instance.isActive, isFalse);
      TvPip.instance.debugFloat(controller, channel);
      expect(TvPip.instance.isActive, isTrue);
      expect(TvPip.instance.floats(controller), isTrue);
      expect(TvPip.instance.floats(other), isFalse);
      expect(TvPip.instance.floating.value?.id, channel.id);
    });

    test('another corner and the sound go to the window', () async {
      TvPip.instance.debugFloat(controller, channel);
      await TvPip.instance.move(TvPipCorner.topLeft, TvPipSize.small);
      await TvPip.instance.setSound(true);
      expect(calls.map((c) => c.method), ['move', 'setMuted']);
      expect(calls[0].arguments, {'corner': 'tl', 'size': 'small'});
      expect(calls[1].arguments, {'muted': false});
      expect(TvPip.instance.soundNow, isTrue);
    });

    test('nothing floating: no call to Android', () async {
      await TvPip.instance.move(TvPipCorner.topLeft, TvPipSize.small);
      await TvPip.instance.setSound(true);
      expect(calls, isEmpty);
    });

    testWidgets('card trailers (with sound) stay quiet', (tester) async {
      TvPip.instance.debugFloat(controller, channel);
      final slot = CardTrailerSlot();
      addTearDown(slot.dispose);
      slot.arm(
        place: 'row',
        id: 'movie',
        stillHere: () => true,
        find: () async => Uri.parse('https://example.com/trailer.mp4'),
      );
      await tester.pump(const Duration(seconds: 2));
      expect(slot.current.value, isNull);
    });

    testWidgets('a card trailer plays again once it closed', (tester) async {
      final slot = CardTrailerSlot();
      addTearDown(slot.dispose);
      slot.arm(
        place: 'row',
        id: 'movie',
        stillHere: () => true,
        find: () async => Uri.parse('https://example.com/trailer.mp4'),
      );
      await tester.pump(const Duration(seconds: 2));
      expect(slot.current.value?.id, 'movie');
    });
  });

  test('the closing Send-log line names frames, drops, video and decoder', () {
    expect(
        TvPip.summaryOf({
          'seconds': 43,
          'rendered': 2608,
          'dropped': 5,
          'video': '1920x1080',
          'decoder': 'c2.amlogic.avc.decoder',
        }),
        ' after 43 s: 2608 frames shown, 5 dropped, video 1920x1080, '
        'decoder c2.amlogic.avc.decoder');
    expect(TvPip.summaryOf(null), '');
  });
}
