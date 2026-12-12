import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/services/apple_tv_comeback.dart';

void main() {
  void go(WidgetTester tester, List<AppLifecycleState> states) {
    for (final s in states) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
  }

  const toHome = [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ];
  const back = [
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ];

  testWidgets('the Home screen and back: one call', (tester) async {
    final calls = <Duration>[];
    final listener = AppleTvComeback.listen(calls.add, enabled: true)!;
    addTearDown(listener.dispose);
    go(tester, toHome);
    expect(calls, isEmpty);
    go(tester, back);
    expect(calls, hasLength(1));
    // Each return counts once.
    go(tester, toHome);
    go(tester, back);
    expect(calls, hasLength(2));
  });

  testWidgets('Control Center over the app (inactive only): nothing',
      (tester) async {
    final calls = <Duration>[];
    final listener = AppleTvComeback.listen(calls.add, enabled: true)!;
    addTearDown(listener.dispose);
    go(tester, const [AppLifecycleState.inactive, AppLifecycleState.resumed]);
    expect(calls, isEmpty);
  });

  testWidgets('leaving calls onHidden once, before the return', (tester) async {
    final events = <String>[];
    final listener = AppleTvComeback.listen((_) => events.add('back'),
        onHidden: () => events.add('hidden'), enabled: true)!;
    addTearDown(listener.dispose);
    go(tester, toHome);
    expect(events, ['hidden']);
    go(tester, back);
    expect(events, ['hidden', 'back']);
    go(tester, const [AppLifecycleState.inactive, AppLifecycleState.resumed]);
    expect(events, ['hidden', 'back'], reason: 'Control Center: no hide');
    go(tester, toHome);
    go(tester, back);
    expect(events, ['hidden', 'back', 'hidden', 'back']);
  });

  group('Free the connection when you leave (Apple TV)', () {
    test('off (the default): never', () {
      expect(AppleTvComeback.freeConnectionAway(), isFalse);
      expect(
          AppleTvComeback.releasesOnHide(enabled: false, live: true), isFalse);
    });

    test('on: a live channel playing lets go as the app is hidden', () {
      expect(AppleTvComeback.releasesOnHide(enabled: true, live: true), isTrue);
    });

    test('on: not a movie, catch-up, a paused channel or PiP', () {
      expect(
          AppleTvComeback.releasesOnHide(enabled: true, live: false), isFalse);
      expect(
          AppleTvComeback.releasesOnHide(
              enabled: true, live: true, catchup: true),
          isFalse);
      expect(
          AppleTvComeback.releasesOnHide(
              enabled: true, live: true, pausedByViewer: true),
          isFalse);
      expect(
          AppleTvComeback.releasesOnHide(enabled: true, live: true, pip: true),
          isFalse);
    });
  });

  test('off Apple TV: no listener', () {
    expect(AppleTvComeback.listen((_) {}, enabled: false), isNull);
  });
}
