// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

/// sqflite's "Warning database has been locked for 0:00:10.000000. Make sure
/// you always use the transaction object for database operations during a
/// transaction", printed once per call that waited 10 s for its database:
/// counted here instead, and [PerfDiagnostics] prints one `DbLocks:` line
/// per 10 s window. An onn 4K Pro with a 131k-movie playlist (LOG-QTEEMX /
/// LOG-M64H85, 2026-12-13) printed 20-90 of them a second for minutes: they
/// filled Send log's last 3,000 lines and the session file's 1 MB, so both
/// logs lost their launch, version and whatever started the flood.
class DbLockWarnings {
  DbLockWarnings._();

  static int _window = 0;
  static int _total = 0;
  static bool _installed = false;

  /// sqflite's own wait before a call counts (its default).
  static const wait = Duration(seconds: 10);

  /// Takes sqflite's warning over (every database, every platform). Before
  /// the first database opens; once.
  static void install({Duration after = wait}) {
    if (_installed) return;
    _installed = true;
    Sqflite.setLockWarningInfo(duration: after, callback: note);
  }

  /// One call waited [wait] for its database.
  @visibleForTesting
  static void note() {
    _window++;
    _total++;
  }

  /// Calls counted since the launch.
  static int get total => _total;

  /// The `DbLocks:` line for the window that just ended (null when no call
  /// waited), and a new window.
  static String? takeWindowLine() {
    final n = _window;
    _window = 0;
    if (n == 0) return null;
    return 'DbLocks: $n call${n == 1 ? '' : 's'} waited over '
        '${wait.inSeconds} s for a database in the last 10 s '
        '($_total this run)';
  }

  @visibleForTesting
  static void debugReset() {
    _window = 0;
    _total = 0;
    _installed = false;
  }
}

/// One trivial read on a database: true once it answered, false when that
/// database isn't open (its label is left out).
typedef DbPing = Future<bool> Function();

/// How long one read waited on each database ([PerfDiagnostics]' `dbWait`):
/// the length of that database's queue. A database's next read is never
/// sent while its last one hasn't answered: the diagnostic never adds to a
/// queue that's already long (`label=waiting Ns` instead).
class DbPings {
  DbPings(this._pings, {this.limit = const Duration(seconds: 30)});

  final Map<String, DbPing> _pings;

  /// A read this slow is reported as `>Ns` (it goes on: the next rounds
  /// say how long it has been waiting).
  final Duration limit;

  final Map<String, Stopwatch> _waiting = {};

  /// One read per database, all at once. `label=Nms`, `label=>30s`,
  /// `label=waiting Ns` (the last read hasn't answered: none sent) or
  /// `label=failed`; a database that isn't open is left out.
  Future<List<String>> round() async {
    final entries = <MapEntry<String, Future<String?>>>[];
    for (final e in _pings.entries) {
      final label = e.key;
      final waiting = _waiting[label];
      if (waiting != null) {
        entries.add(MapEntry(
            label, Future.value('waiting ${waiting.elapsed.inSeconds}s')));
        continue;
      }
      final watch = Stopwatch()..start();
      _waiting[label] = watch;
      final Future<bool> read;
      try {
        read = e.value();
      } catch (_) {
        _waiting.remove(label);
        entries.add(MapEntry(label, Future.value('failed')));
        continue;
      }
      // Off the waiting list when it really answers, not at [limit].
      unawaited(read.then((_) {}, onError: (Object _) {}).whenComplete(() {
        if (identical(_waiting[label], watch)) _waiting.remove(label);
      }));
      entries.add(MapEntry(
          label,
          read
              .then<String?>(
                  (open) => open ? '${watch.elapsedMilliseconds}ms' : null)
              .timeout(limit, onTimeout: () => '>${limit.inSeconds}s')
              .catchError((Object _) => 'failed')));
    }
    final results = await Future.wait(entries.map((e) => e.value));
    return [
      for (var i = 0; i < entries.length; i++)
        if (results[i] != null) '${entries[i].key}=${results[i]}'
    ];
  }

  /// A `dbWait` entry worth a line: a read of a second or more, or one
  /// that didn't answer.
  static bool slow(String entry) {
    final value = entry.substring(entry.indexOf('=') + 1);
    if (!value.endsWith('ms') || value.startsWith('>')) return true;
    final ms = int.tryParse(value.substring(0, value.length - 2));
    return ms == null || ms >= 1000;
  }
}
