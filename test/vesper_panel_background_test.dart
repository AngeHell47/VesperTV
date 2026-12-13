// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/l10n/l10n.dart';
import 'package:nox_iptv/screens/vesper_ai/vesper_panel.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/services/vesper_ai/voice_input.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Google TV with Gemini opens Google's page for voice (Evilmaggot,
/// 2026-12-13): listening stops, and the panel says so on return.
void main() {
  const sentence =
      'Listening stopped because another screen opened. Press Talk to try again, or type instead.';

  late List<String> calls;

  Future<void> open(WidgetTester t) async {
    VoiceInput.debugNative = true;
    addTearDown(() => VoiceInput.debugNative = null);
    calls = [];
    final m = t.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('vespertv/voice'),
        (call) async {
      calls.add(call.method);
      return call.method == 'available' || call.method == 'hasPermission'
          ? true
          : null;
    });
    m.setMockStreamHandler(const EventChannel('vespertv/voice/events'),
        MockStreamHandler.inline(onListen: (_, __) {}));
    SharedPreferences.setMockInitialValues({});
    final storage = StorageService();
    await storage.init();
    final prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = true;
    await t.pumpWidget(ChangeNotifierProvider.value(
        value: prefs,
        child: const MaterialApp(home: Scaffold(body: VesperPanel()))));
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 20));
    }
    expect(find.text('Listening...'), findsOneWidget);
    expect(calls, contains('start'));
    calls.clear();
  }

  /// The recognizer says [event]. VoiceInput keeps one stream for the whole
  /// run, so it goes over the channel, not through a test's own sink.
  Future<void> says(WidgetTester t, Map<String, Object?> event) =>
      t.binding.defaultBinaryMessenger.handlePlatformMessage(
          'vespertv/voice/events',
          const StandardMethodCodec().encodeSuccessEnvelope(event),
          (_) {});

  void away(WidgetTester t) {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
  }

  Future<void> back(WidgetTester t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump(const Duration(milliseconds: 50));
  }

  testWidgets('pushed to the background while listening', (t) async {
    await open(t);
    away(t);
    await back(t);
    expect(calls, contains('cancel'));
    expect(find.text(sentence), findsOneWidget);
    expect(find.text('Listening...'), findsNothing);
    // Talk listens again.
    calls.clear();
    await t.tap(find.text('Talk'));
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 20));
    }
    expect(calls, contains('start'));
    expect(find.text('Listening...'), findsOneWidget);
  });

  testWidgets('the recognizer gave up just before: the same sentence',
      (t) async {
    await open(t);
    await says(t, {'type': 'error', 'code': 'error11'});
    await says(t, {'type': 'end'});
    await t.pump(const Duration(milliseconds: 50));
    away(t);
    await back(t);
    expect(find.text(sentence), findsOneWidget);
  });

  testWidgets('a system overlay alone (inactive) keeps listening', (t) async {
    await open(t);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump(const Duration(milliseconds: 50));
    expect(find.text('Listening...'), findsOneWidget);
    expect(calls, isNot(contains('cancel')));
  });

  test('in the 8 languages', () {
    for (final l in ['fr', 'es', 'it', 'de', 'el', 'pl', 'pt', 'uk']) {
      expect(File('lib/l10n/$l.dart').readAsStringSync(), contains(sentence));
    }
    expect(L10n.code, isNotEmpty);
  });
}
