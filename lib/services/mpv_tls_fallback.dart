// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:io';

import 'package:flutter/foundation.dart';

import 'storage_service.dart';

/// Servers mpv's own TLS can't talk to: their streams open through the
/// app's loopback relay (`PlaylistDnsRelay`), where Dart does the TLS.
///
/// mpv's ffmpeg on iPhone / iPad / Apple TV / Mac is media_kit's
/// libmpv-darwin-build (ffmpeg 6.0 + mbedTLS 3.4.1, whose default build has
/// no TLS 1.3), and the Windows libmpv also does TLS with mbedTLS. A server
/// that only speaks TLS 1.3 (or ciphers that build lacks) can't be opened:
/// GitHub #28 (ishtaliano, iPhone, since 1.0.74; LOG-WZJQCV:
/// `tls: mbedtls_ssl_handshake returned -0x4e`, while the app's own request
/// and AetherEngine got 200). Measured on the PC's libmpv: a TLS 1.3-only
/// server = "tls: A fatal alert ..." + "Failed to open"; TLS 1.2 opens.
/// Linux uses the system's libmpv (its own TLS) and Android ExoPlayer.
///
/// A server is noted once mpv logged a TLS failure on a stream of it and
/// the app's own request to that stream was answered (not refused).
/// Remembered by host name on this device (never synced or transferred),
/// [_max] at most.
class MpvTlsFallback {
  MpvTlsFallback._();

  static const int _max = 50;

  /// Bumped when a server is noted: a movie mpv failed to open opens again
  /// (live channels reconnect by themselves).
  static final ValueNotifier<int> added = ValueNotifier(0);
  static final Set<String> _hosts = {};
  static StorageService? _storage;

  /// mpv here does its own TLS with mbedTLS.
  static bool get supported =>
      debugSupported ?? (!kIsWeb && !Platform.isAndroid && !Platform.isLinux);

  @visibleForTesting
  static bool? debugSupported;

  static void init(StorageService storage) {
    _storage = storage;
    _hosts
      ..clear()
      ..addAll(storage.getMpvTlsHosts());
  }

  /// [uri]'s server is one mpv can't reach itself.
  static bool covers(Uri uri) =>
      supported && uri.host.isNotEmpty && _hosts.contains(_key(uri));

  /// An mpv log line from ffmpeg's TLS layer ("tls: mbedtls_ssl_handshake
  /// returned -0x4e", "tls: A fatal alert message was received ...").
  static bool isTlsTrouble(String prefix, String text) =>
      prefix.toLowerCase().startsWith('ffmpeg') &&
      text.trimLeft().toLowerCase().startsWith('tls:');

  /// mpv's TLS failed on [uri] and the provider answers it ([status] < 400
  /// to the app's own request): its server goes through the relay from now
  /// on. False when nothing changed (not here, refused, already noted).
  static bool note(Uri uri, {required int? status, required String what}) {
    if (!supported || uri.host.isEmpty) return false;
    if (status == null || status >= 400) return false;
    final key = _key(uri);
    if (!_hosts.add(key)) return false;
    while (_hosts.length > _max) {
      _hosts.remove(_hosts.first);
    }
    _storage?.setMpvTlsHosts(_hosts);
    added.value++;
    debugPrint('MpvTls: mpv\'s TLS failed on $what (${uri.scheme}), the '
        'app answers it: its streams go through the app\'s relay from now on');
    return true;
  }

  static String _key(Uri uri) => uri.host.toLowerCase();

  @visibleForTesting
  static void debugReset() {
    _hosts.clear();
    _storage = null;
    debugSupported = null;
  }
}
