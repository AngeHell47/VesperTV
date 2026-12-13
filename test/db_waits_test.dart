// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/services/db_waits.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  group('DbLockWarnings', () {
    setUp(DbLockWarnings.debugReset);

    test('one line per window with the count, then quiet', () {
      DbLockWarnings.note();
      DbLockWarnings.note();
      DbLockWarnings.note();
      final line = DbLockWarnings.takeWindowLine();
      expect(line, startsWith('DbLocks: 3 calls waited over 10 s'));
      expect(line, endsWith('(3 this run)'));
      expect(DbLockWarnings.takeWindowLine(), isNull);
      DbLockWarnings.note();
      expect(
          DbLockWarnings.takeWindowLine(),
          'DbLocks: 1 call waited over 10 s for a database in the last 10 s '
          '(4 this run)');
      expect(DbLockWarnings.total, 4);
    });

    test(
        "counts sqflite's own warning: each call queued behind a long "
        'transaction, none printed', () async {
      sqfliteFfiInit();
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      addTearDown(db.close);
      // sqflite's wait, short for the test (10 s in the app).
      DbLockWarnings.install(after: const Duration(milliseconds: 50));
      final printed = <String>[];
      final hold = Completer<void>();
      await runZoned(() async {
        final txn = db.transaction((_) => hold.future);
        // Five reads outside the transaction: each waits for its end.
        final reads = [for (var i = 0; i < 5; i++) db.rawQuery('SELECT 1')];
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(DbLockWarnings.total, 5);
        hold.complete();
        await txn;
        await Future.wait(reads);
      },
          zoneSpecification: ZoneSpecification(
              print: (self, parent, zone, line) => printed.add(line)));
      expect(printed, isEmpty);
      expect(DbLockWarnings.takeWindowLine(),
          startsWith('DbLocks: 5 calls waited'));
      // A read that never waited doesn't count.
      await db.rawQuery('SELECT 1');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(DbLockWarnings.takeWindowLine(), isNull);
    });
  });

  group('DbPings', () {
    test('answered, not open, failed', () async {
      final pings = DbPings({
        'catalog': () async => true,
        'hub': () async => false,
        'posters': () async => throw StateError('closed'),
        'epgRead': () => throw StateError('no reader'),
      });
      final waits = await pings.round();
      expect(waits, hasLength(3));
      expect(waits.first, matches(RegExp(r'^catalog=\d+ms$')));
      expect(waits, contains('posters=failed'));
      expect(waits, contains('epgRead=failed'));
      expect(waits.where(DbPings.slow).toList(),
          ['posters=failed', 'epgRead=failed']);
    });

    test('never sends a second read while the first one waits', () async {
      var calls = 0;
      var answer = Completer<bool>();
      final pings = DbPings({
        'posters': () {
          calls++;
          return answer.future;
        },
      }, limit: const Duration(milliseconds: 20));
      expect(await pings.round(), [startsWith('posters=>')]);
      expect(calls, 1);
      final again = await pings.round();
      expect(again, [startsWith('posters=waiting ')]);
      expect(DbPings.slow(again.single), isTrue);
      expect(calls, 1);
      answer.complete(true);
      await Future<void>.delayed(Duration.zero);
      answer = Completer<bool>()..complete(true);
      expect(await pings.round(), [matches(RegExp(r'^posters=\d+ms$'))]);
      expect(calls, 2);
    });

    test('slow: a second or more, or no answer', () {
      expect(DbPings.slow('catalog=12ms'), isFalse);
      expect(DbPings.slow('catalog=999ms'), isFalse);
      expect(DbPings.slow('catalog=1000ms'), isTrue);
      expect(DbPings.slow('epg=>30s'), isTrue);
      expect(DbPings.slow('hub=waiting 40s'), isTrue);
      expect(DbPings.slow('posters=failed'), isTrue);
    });
  });
}
