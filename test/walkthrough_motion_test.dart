// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/screens/walkthrough/walkthrough_card.dart';
import 'package:nox_iptv/screens/walkthrough/walkthrough_motion.dart';
import 'package:nox_iptv/screens/walkthrough/walkthrough_screen.dart';
import 'package:nox_iptv/screens/walkthrough/walkthrough_step.dart';
import 'package:nox_iptv/screens/walkthrough/walkthrough_store.dart';
import 'package:nox_iptv/widgets/mode_button.dart';

class _Page extends WalkthroughStep {
  const _Page(this.id, this.section, {this.hero = false});

  @override
  final String id;

  @override
  final String section;
  final bool hero;

  @override
  Widget build(BuildContext context, WalkthroughHost host) => WalkthroughCard(
        hero: hero,
        celebrate: id == 'z',
        picture: hero ? const Icon(Icons.star, size: 60) : null,
        title: 'Page $id',
        body: 'Body of $id',
        actions: [
          WalkthroughAction('Next', host.next, primary: true),
          WalkthroughAction('Skip', host.skipSection),
          WalkthroughAction('Back', host.back),
        ],
      );
}

const _steps = [
  _Page('a', 'one', hero: true),
  _Page('b', 'one'),
  _Page('c', 'two'),
  _Page('z', 'three'),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpHost(WidgetTester tester,
      {bool reduce = false, Size size = const Size(960, 540)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduce),
        child: child!,
      ),
      home: WalkthroughScreen(
          steps: _steps, store: MemoryWalkthroughStore(), onFinished: () {}),
    ));
    await tester.pumpAndSettle();
  }

  double titleX(WidgetTester tester, String id) =>
      tester.getCenter(find.text('Page $id')).dx;

  Future<void> tap(WidgetTester tester, String label) async {
    await tester.tap(find.widgetWithText(InkWell, label).first);
  }

  /// The page the remote is on: the id of the page holding the focus, and
  /// which of its buttons.
  (String?, String?) focusedPage() {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) return (null, null);
    String? page;
    context.visitAncestorElements((e) {
      final key = e.widget.key;
      if (e.widget is KeyedSubtree &&
          key is ValueKey &&
          '${key.value}'.startsWith('walkthrough-')) {
        page = '${key.value}';
        return false;
      }
      return true;
    });
    final button = context.findAncestorWidgetOfExactType<ModeButton>();
    return (page, button?.label);
  }

  testWidgets(
      'Next comes in from the right, settles, focus on its first button',
      (tester) async {
    await pumpHost(tester);
    final rest = titleX(tester, 'a');
    expect(focusedPage(), ('walkthrough-a', 'Next'));

    await tap(tester, 'Next');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    // On its way: still to the right of its place.
    final mid = titleX(tester, 'b');
    expect(mid, greaterThan(rest + 4));
    // The old page is gone at once (nothing else can take the remote).
    expect(find.text('Page a'), findsNothing);
    expect(focusedPage(), ('walkthrough-b', 'Next'));

    await tester.pumpAndSettle();
    expect(titleX(tester, 'b'), closeTo(rest, 0.01));
    expect(focusedPage(), ('walkthrough-b', 'Next'));
    // Nothing keeps running once the page has arrived.
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('Back comes in from the left', (tester) async {
    await pumpHost(tester);
    final rest = titleX(tester, 'a');
    await tap(tester, 'Next');
    await tester.pumpAndSettle();
    await tap(tester, 'Back');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(titleX(tester, 'a'), lessThan(rest - 4));
    expect(focusedPage().$1, 'walkthrough-a');
    await tester.pumpAndSettle();
    expect(titleX(tester, 'a'), closeTo(rest, 0.01));
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('skipping a section moves further than a Next', (tester) async {
    await pumpHost(tester);
    final rest = titleX(tester, 'a');
    await tap(tester, 'Next');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final next = titleX(tester, 'b') - rest;
    await tester.pumpAndSettle();
    // b -> c is another section: Skip from b goes to c.
    await tap(tester, 'Skip');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final skip = titleX(tester, 'c') - rest;
    expect(skip, greaterThan(next));
    await tester.pumpAndSettle();
    expect(focusedPage(), ('walkthrough-c', 'Next'));
  });

  testWidgets('reduce motion: no slide, only a quick fade', (tester) async {
    await pumpHost(tester, reduce: true);
    final rest = titleX(tester, 'a');
    await tap(tester, 'Next');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(titleX(tester, 'b'), closeTo(rest, 0.01));
    // Faded in within 180 ms; nothing of ours is left running after that
    // (the button's own focus fade is a little longer).
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.binding.transientCallbackCount, 0);
    expect(focusedPage(), ('walkthrough-b', 'Next'));
    // Back: the same.
    await tap(tester, 'Back');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(titleX(tester, 'a'), closeTo(rest, 0.01));
    await tester.pumpAndSettle();
  });

  testWidgets('the progress bar fills from where it was', (tester) async {
    await pumpHost(tester);
    double fill() => tester
        .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
        .value!;
    expect(fill(), closeTo(1 / 4, 0.001));
    await tap(tester, 'Next');
    await tester.pump();
    // The first frame of the next page still shows the old fill.
    expect(fill(), closeTo(1 / 4, 0.01));
    await tester.pump(const Duration(milliseconds: 600));
    expect(fill(), closeTo(2 / 4, 0.001));
    await tester.pumpAndSettle();
  });

  testWidgets('the first and last pages (hero, burst) settle on a phone too',
      (tester) async {
    await pumpHost(tester, size: const Size(360, 640));
    expect(find.byIcon(Icons.star), findsOneWidget);
    await tap(tester, 'Skip');
    await tester.pumpAndSettle();
    await tap(tester, 'Skip');
    await tester.pumpAndSettle();
    expect(find.text('Page z'), findsOneWidget);
    expect(
        find.byWidgetPredicate(
            (w) => w is CustomPaint && w.painter is WalkthroughBurstPainter),
        findsOneWidget,
        reason: 'the last page has its burst');
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the sky rests once its time is up', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: SizedBox.expand(
          child: WalkthroughSky(serial: 0, direction: 0, shooting: false)),
    ));
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    await tester.pump(const Duration(seconds: 5));
    expect(tester.binding.transientCallbackCount, 0);
    // A new page wakes it...
    await tester.pumpWidget(const MaterialApp(
      home: SizedBox.expand(
          child: WalkthroughSky(serial: 1, direction: 1, shooting: true)),
    ));
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    await tester.pump(const Duration(seconds: 5));
    expect(tester.binding.transientCallbackCount, 0);
    // ...a rebuild with the same page does not...
    await tester.pumpWidget(const MaterialApp(
      home: SizedBox.expand(
          child: WalkthroughSky(serial: 1, direction: 1, shooting: true)),
    ));
    expect(tester.binding.transientCallbackCount, 0);
    // ...and a covered one (the coach's screen over it) does not run.
    await tester.pumpWidget(const MaterialApp(
      home: TickerMode(
        enabled: false,
        child: SizedBox.expand(
            child: WalkthroughSky(serial: 2, direction: 1, shooting: true)),
      ),
    ));
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('Next pressed again mid-slide: the page after, focus on it',
      (tester) async {
    await pumpHost(tester);
    final rest = titleX(tester, 'a');
    await tap(tester, 'Next');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tap(tester, 'Next'); // b's, still sliding in
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Page b'), findsNothing);
    expect(focusedPage(), ('walkthrough-c', 'Next'));
    await tester.pumpAndSettle();
    expect(titleX(tester, 'c'), closeTo(rest, 0.01));
    expect(focusedPage(), ('walkthrough-c', 'Next'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a page drawn again (a new language, a new size) stays put',
      (tester) async {
    await pumpHost(tester);
    await tap(tester, 'Next');
    await tester.pumpAndSettle();
    final rest = titleX(tester, 'b');
    // The host built again, as a language change does.
    tester.element(find.byType(WalkthroughScreen)).markNeedsBuild();
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 0, reason: 'no replay');
    expect(titleX(tester, 'b'), rest);
    tester.view.physicalSize = const Size(1280, 720);
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 0);
    expect(focusedPage(), ('walkthrough-b', 'Next'));
  });
}
