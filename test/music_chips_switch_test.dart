// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

// V-Musik Home's chips (owner, 2026-12-12: "the top pills should now show the
// genre I chose", "the option to toggle the Mood option or my genre").

import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/screens/music/music_tabs.dart';
import 'package:nox_iptv/services/music/music_models.dart';
import 'package:nox_iptv/services/music/music_taste.dart';

MusicCollection mood(String title) => MusicCollection(
    id: 'FEmusic_moods_and_genres_category',
    kind: MusicCollectionKind.mood,
    title: title,
    params: 'p-$title');

void main() {
  final moods = [
    for (final t in ['1960s', 'Sad', 'Chill', 'Blues']) mood(t)
  ];
  final picks = [mood('Country'), mood('Rock')];

  test('no genres picked: the service moods', () {
    expect(musicChipItems(MusicTaste.empty, moods).map((m) => m.title),
        ['1960s', 'Sad', 'Chill', 'Blues']);
  });

  test('genres picked: My genres by default, in their order', () {
    final taste = MusicTaste(genres: picks);
    expect(
        musicChipItems(taste, moods).map((m) => m.title), ['Country', 'Rock']);
  });

  test('the switch on Moods & genres: the service moods again', () {
    final taste = MusicTaste(genres: picks, moodChips: true);
    expect(musicChipItems(taste, moods).map((m) => m.title),
        ['1960s', 'Sad', 'Chill', 'Blues']);
  });

  test('at most max chips', () {
    final many = [for (var i = 0; i < 20; i++) mood('m$i')];
    expect(musicChipItems(MusicTaste.empty, many, max: 14), hasLength(14));
  });

  test('the switch is saved with the picks and kept by copyWith', () {
    final taste = MusicTaste(genres: picks, moodChips: true);
    final back = MusicTaste.fromJson(taste.toJson());
    expect(back.moodChips, isTrue);
    expect(back.genres.map((g) => g.title), ['Country', 'Rock']);
    expect(back.copyWith(dismissed: true).moodChips, isTrue);
    expect(MusicTaste.fromJson(MusicTaste(genres: picks).toJson()).moodChips,
        isFalse);
  });

  test('the switch changes no Home row (not in the signature)', () {
    expect(MusicTaste(genres: picks, moodChips: true).signature,
        MusicTaste(genres: picks).signature);
  });
}
