// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// VesperTV's own file: GNU GPL v3 with the App Store exception, not BSD (see
// LICENSE-VESPERTV.md in the video_player_android folder).
package io.flutter.plugins.videoplayer;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.RobolectricTestRunner;

/**
 * The read-ahead ring's size from the box's memory (2026-12-13: Shield Pro freezes on big
 * remuxes; owner: aim for 60 s of a 100 GB / ~111 Mbit/s remux where the memory is there, and
 * the Homatics must not get worse).
 */
@RunWith(RobolectricTestRunner.class)
public class ReadAheadMemoryTest {
  private static final long MB = 1L << 20;

  private static ReadAheadMemory.Plan plan(
      long totalMb, long freeMb, long thresholdMb, boolean lowRam, int sdk) {
    return ReadAheadMemory.plan(totalMb * MB, freeMb * MB, thresholdMb * MB, lowRam, sdk);
  }

  /** Seconds of a 111 Mbit/s remux in [bytes] (the player's own 256 MB added by the caller). */
  private static double seconds(long bytes) {
    return bytes * 8.0 / 111e6;
  }

  @Test
  public void homaticsWithItsSwapFullKeepsTodaysRing() {
    // Owner's box, 2026-11-21: memory full, swap 811 of 819 MB.
    ReadAheadMemory.Plan p = plan(3891, 650, 226, false, 34);
    assertEquals(64 * MB, p.ringBytes);
    assertTrue(p.nativeMemory);
    assertEquals("little memory free", p.why);
  }

  @Test
  public void homaticsJustStartedGetsAQuarterOfItsMemory() {
    ReadAheadMemory.Plan p = plan(3891, 2200, 226, false, 34);
    assertEquals(968 * MB, p.ringBytes);
    assertEquals("a quarter of the memory", p.why);
  }

  @Test
  public void shieldProWithRoomHoldsAMinuteOfA100GbRemux() {
    long player = 256 * MB;
    ReadAheadMemory.Plan p = plan(3020, 1300, 216, false, 30);
    assertEquals(648 * MB, p.ringBytes);
    assertEquals("the memory free", p.why);
    assertTrue(seconds(p.ringBytes + player) >= 60);
    ReadAheadMemory.Plan more = plan(3020, 1500, 216, false, 30);
    assertEquals(752 * MB, more.ringBytes);
    assertEquals("a quarter of the memory", more.why);
    assertTrue(seconds(more.ringBytes + player) >= 70);
  }

  @Test
  public void shieldProBusyGetsLessButNeverUnder64Mb() {
    assertEquals(248 * MB, plan(3020, 900, 216, false, 30).ringBytes);
    assertEquals(64 * MB, plan(3020, 700, 216, false, 30).ringBytes);
  }

  @Test
  public void smallBoxesKeepTodaysRing() {
    // Fire TV Stick 4K Max (2 GB), a 1.7 GB stick (low RAM).
    ReadAheadMemory.Plan stick = plan(1946, 900, 150, false, 30);
    assertEquals(64 * MB, stick.ringBytes);
    assertEquals("a small box", stick.why);
    assertEquals(64 * MB, plan(1700, 600, 120, true, 28).ringBytes);
  }

  @Test
  public void beforeAndroid81TheRingStaysInTheJavaHeap() {
    ReadAheadMemory.Plan p = plan(4000, 3000, 200, false, 26);
    assertEquals(64 * MB, p.ringBytes);
    assertFalse(p.nativeMemory);
  }

  @Test
  public void neverMoreThan1Gb() {
    assertEquals(1024 * MB, plan(16000, 12000, 300, false, 34).ringBytes);
  }
}
