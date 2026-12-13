// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// VesperTV's own file: GNU GPL v3 with the App Store exception, not BSD (see
// LICENSE-VESPERTV.md in the video_player_android folder).
package io.flutter.plugins.videoplayer;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertTrue;

import androidx.annotation.OptIn;
import androidx.media3.common.C;
import androidx.media3.common.Format;
import androidx.media3.common.MimeTypes;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.common.util.Util;
import androidx.media3.extractor.Extractor;
import androidx.media3.extractor.PositionHolder;
import androidx.media3.extractor.TrackOutput;
import androidx.media3.extractor.ts.TsExtractor;
import androidx.media3.test.utils.FakeExtractorInput;
import androidx.media3.test.utils.FakeExtractorOutput;
import androidx.media3.test.utils.FakeTrackOutput;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.RobolectricTestRunner;

/**
 * TsSplice against media3's own TS reader, with streams spliced like Tuliprox does: a new PAT/PMT
 * (versions continued), then the next source's packets with their own PIDs and timestamps. And
 * TsResend: what the provider's server resends after our reopen is not played twice.
 */
@RunWith(RobolectricTestRunner.class)
@OptIn(markerClass = UnstableApi.class)
public class TsSpliceTest {
  private static final int FRAMES = 60;
  /** One AAC frame at 48 kHz in 90 kHz ticks (21.33 ms). */
  private static final long FRAME_TICKS = 1920;

  /** A Tuliprox-like stream: source A, then source B spliced in at a new PAT/PMT. */
  private static byte[] spliced(int pidA, int pidB, long ptsA, long ptsB) {
    Ts ts = new Ts();
    ts.pat(0, 0x1000).pmt(0x1000, 0, pidA, 0x0F);
    for (int i = 0; i < FRAMES; i++) ts.adts(pidA, ptsA + i * FRAME_TICKS);
    // Source B: other PMT PID when the audio PID changes too, versions continued.
    int pmtB = pidB == pidA ? 0x1000 : 0x1001;
    ts.cc.clear();
    ts.pat(1, pmtB).pmt(pmtB, 1, pidB, 0x0F);
    for (int i = 0; i < FRAMES; i++) ts.adts(pidB, ptsB + i * FRAME_TICKS);
    return ts.bytes();
  }

  private static FakeTrackOutput onlyTrack(FakeExtractorOutput output) {
    assertEquals(1, output.numberOfTracks);
    return output.trackOutputs.valueAt(0);
  }

  private static FakeExtractorOutput extract(Extractor extractor, byte[] data, boolean live)
      throws IOException {
    FakeExtractorOutput output = new FakeExtractorOutput();
    extractor.init(output);
    FakeExtractorInput input =
        new FakeExtractorInput.Builder()
            .setData(data)
            .setSimulateUnknownLength(live)
            .setSimulatePartialReads(true)
            .build();
    PositionHolder position = new PositionHolder();
    int result = Extractor.RESULT_CONTINUE;
    while (result != Extractor.RESULT_END_OF_INPUT) {
      result = extractor.read(input, position);
      if (result == Extractor.RESULT_SEEK) input.setPosition((int) position.position);
    }
    return output;
  }

  private static TsSplice.SplicingExtractor splicing(StreamStats stats) {
    return new TsSplice.SplicingExtractor(new TsExtractor(), stats);
  }

  /** Every sample after the first continues the one before by about a frame. */
  private static void assertContinuous(FakeTrackOutput track, int samples) {
    assertEquals(samples, track.getSampleCount());
    for (int i = 1; i < samples; i++) {
      long step = track.getSampleTimeUs(i) - track.getSampleTimeUs(i - 1);
      assertTrue("sample " + i + " steps " + step + " us", step > 15_000 && step < 30_000);
    }
  }

  @Test
  public void mediaThreeAloneJumpsBackWhenTheSourceChanges() throws IOException {
    // What froze the Homatics: same PIDs, the next source 15 s behind.
    FakeTrackOutput track =
        onlyTrack(extract(new TsExtractor(), spliced(0x101, 0x101, 9_000_000, 7_650_000), true));
    assertEquals(2 * FRAMES, track.getSampleCount());
    long step = track.getSampleTimeUs(FRAMES) - track.getSampleTimeUs(FRAMES - 1);
    assertTrue("jumped " + step, step < -14_000_000);
  }

  @Test
  public void aJumpBackContinuesRightAfterTheLastSample() throws IOException {
    StreamStats stats = new StreamStats(null);
    TsSplice.SplicingExtractor extractor = splicing(stats);
    FakeTrackOutput track =
        onlyTrack(extract(extractor, spliced(0x101, 0x101, 9_000_000, 7_650_000), true));
    assertContinuous(track, 2 * FRAMES);
    assertEquals(1, stats.tsSplices.get());
    assertEquals(1, stats.tsJumps.get());
  }

  @Test
  public void aJumpAheadContinuesToo() throws IOException {
    FakeTrackOutput track =
        onlyTrack(extract(splicing(null), spliced(0x101, 0x101, 9_000_000, 90_000_000), true));
    assertContinuous(track, 2 * FRAMES);
  }

  @Test
  public void mediaThreeAloneLosesASourceWithOtherPids() throws IOException {
    FakeTrackOutput track =
        onlyTrack(extract(new TsExtractor(), spliced(0x101, 0x201, 9_000_000, 7_650_000), true));
    assertEquals(FRAMES, track.getSampleCount());
  }

  @Test
  public void otherPidsArePlayedOnTheSameTrack() throws IOException {
    StreamStats stats = new StreamStats(null);
    FakeTrackOutput track =
        onlyTrack(extract(splicing(stats), spliced(0x101, 0x201, 9_000_000, 7_650_000), true));
    assertContinuous(track, 2 * FRAMES);
    assertEquals(1, stats.tsSplices.get());
  }

  /** AAC (type 0x0F) then MPEG audio (type 0x03) on the same PID, then AAC again. */
  private static byte[] codecChanges() {
    Ts ts = new Ts();
    ts.pat(0, 0x1000).pmt(0x1000, 0, 0x101, 0x0F);
    for (int i = 0; i < FRAMES; i++) ts.adts(0x101, 9_000_000 + i * FRAME_TICKS);
    ts.cc.clear();
    ts.pat(1, 0x1000).pmt(0x1000, 1, 0x101, 0x03);
    // 1152 samples a frame at 48 kHz = 24 ms = 2160 ticks.
    for (int i = 0; i < FRAMES; i++) ts.mp2(0x101, 7_650_000 + i * 2160L);
    ts.cc.clear();
    ts.pat(2, 0x1000).pmt(0x1000, 2, 0x101, 0x0F);
    for (int i = 0; i < FRAMES; i++) ts.adts(0x101, 30_000_000 + i * FRAME_TICKS);
    return ts.bytes();
  }

  @Test
  public void anotherCodecGetsANewReaderOnTheSameTrack() throws IOException {
    // Owner's Homatics: Sky Sports News HD hevc -> HD (H.264): picture, then sound stopped.
    StreamStats stats = new StreamStats(null);
    TsSplice.SplicingExtractor extractor = splicing(stats);
    FakeExtractorOutput output = extract(extractor, codecChanges(), true);
    FakeTrackOutput track = onlyTrack(output);
    assertEquals(3 * FRAMES, track.getSampleCount());
    for (int i = 1; i < track.getSampleCount(); i++) {
      long step = track.getSampleTimeUs(i) - track.getSampleTimeUs(i - 1);
      assertTrue("sample " + i + " steps " + step + " us", step > 15_000 && step < 30_000);
    }
    assertEquals(2, extractor.newReaders);
    assertEquals(2, stats.tsSplices.get());
    // The track's format followed: AAC, MPEG audio, AAC.
    assertEquals(MimeTypes.AUDIO_AAC, track.lastFormat.sampleMimeType);
  }

  @Test
  public void mediaThreeAloneStopsAtAnotherCodec() throws IOException {
    FakeTrackOutput track = onlyTrack(extract(new TsExtractor(), codecChanges(), true));
    assertTrue(track.getSampleCount() < 3 * FRAMES);
  }

  @Test
  public void aSwitchWithoutAJumpChangesNothing() throws IOException {
    // Two copies of one feed: the next source's clock carries straight on.
    StreamStats stats = new StreamStats(null);
    long next = 9_000_000 + FRAMES * FRAME_TICKS;
    byte[] data = spliced(0x101, 0x101, 9_000_000, next);
    FakeTrackOutput plain = onlyTrack(extract(new TsExtractor(), data, true));
    FakeTrackOutput spliced = onlyTrack(extract(splicing(stats), data, true));
    assertEquals(plain.getSampleCount(), spliced.getSampleCount());
    for (int i = 0; i < plain.getSampleCount(); i++) {
      assertEquals(plain.getSampleTimeUs(i), spliced.getSampleTimeUs(i));
    }
    assertEquals(1, stats.tsSplices.get());
    assertEquals(0, stats.tsJumps.get());
  }

  @Test
  public void aFileIsLeftAlone() throws IOException {
    byte[] data = spliced(0x101, 0x101, 9_000_000, 7_650_000);
    FakeTrackOutput plain = onlyTrack(extract(new TsExtractor(), data, false));
    FakeTrackOutput spliced = onlyTrack(extract(splicing(null), data, false));
    assertEquals(plain.getSampleCount(), spliced.getSampleCount());
    for (int i = 0; i < plain.getSampleCount(); i++) {
      assertEquals(plain.getSampleTimeUs(i), spliced.getSampleTimeUs(i));
    }
  }

  @Test
  public void aDamagedTableIsIgnored() {
    TsSplice.ProgramFollower programs = new TsSplice.ProgramFollower(null);
    Ts ts = new Ts();
    ts.pat(0, 0x1000).pmt(0x1000, 0, 0x101, 0x0F);
    byte[] good = ts.bytes();
    programs.process(good, 0);
    programs.process(good, 188);
    // The next source's PMT with a broken CRC: no new program, no mapping.
    Ts next = new Ts();
    next.pmt(0x1000, 1, 0x201, 0x0F);
    byte[] bad = next.bytes();
    bad[20] ^= 0x01;
    programs.process(bad, 0);
    assertEquals(0, programs.changes);
    assertEquals(0x201, programs.remappedPid(0x201));
  }

  // --- The timeline alone (video in decode order, an audio gap, a late sample) ---

  private static final class Av {
    final StreamStats stats = new StreamStats(null);
    final TsSplice.Timeline timeline;
    final FakeTrackOutput videoOut;
    final FakeTrackOutput audioOut;
    final TrackOutput video;
    final TrackOutput audio;
    int videoSamples;
    int audioSamples;

    Av() {
      FakeExtractorOutput output = new FakeExtractorOutput();
      timeline = new TsSplice.Timeline(output, stats);
      timeline.active = true;
      video = timeline.track(1, C.TRACK_TYPE_VIDEO);
      audio = timeline.track(2, C.TRACK_TYPE_AUDIO);
      video.format(new Format.Builder().setSampleMimeType(MimeTypes.VIDEO_H264).build());
      audio.format(new Format.Builder().setSampleMimeType(MimeTypes.AUDIO_AAC).build());
      videoOut = output.trackOutputs.get(1);
      audioOut = output.trackOutputs.get(2);
    }

    long key(long timeUs) {
      video.sampleMetadata(timeUs, C.BUFFER_FLAG_KEY_FRAME, 0, 0, null);
      return videoOut.getSampleTimeUs(videoSamples++);
    }

    long video(long timeUs) {
      video.sampleMetadata(timeUs, 0, 0, 0, null);
      return videoOut.getSampleTimeUs(videoSamples++);
    }

    long audio(long timeUs) {
      audio.sampleMetadata(timeUs, 0, 0, 0, null);
      return audioOut.getSampleTimeUs(audioSamples++);
    }
  }

  @Test
  public void decodeOrderAndAnAudioGapAreNoJumps() {
    Av av = new Av();
    // I P B B, 40 ms frames: decode order steps back a few frames.
    long[] video = {0, 120_000, 40_000, 80_000, 280_000, 160_000, 200_000, 240_000};
    for (long t : video) assertEquals(t, av.video(t));
    for (long t = 0; t < 300_000; t += 21_333) assertEquals(t, av.audio(t));
    // Sound missing for 4 s while the picture went on: no jump, nothing moved.
    for (long t = 280_000; t < 4_400_000; t += 40_000) assertEquals(t, av.video(t));
    assertEquals(4_300_000, av.audio(4_300_000));
    assertEquals(0, av.timeline.jumps);
  }

  @Test
  public void aLateSampleOfTheOldSourceKeepsItsTime() {
    Av av = new Av();
    for (long t = 0; t <= 1_000_000; t += 40_000) av.video(t);
    for (long t = 0; t <= 1_000_000; t += 20_000) av.audio(t);
    // The next source's sound, 20 s back: continued right after the newest sample.
    long jumped = av.audio(-19_000_000);
    assertTrue(jumped > 1_000_000 && jumped < 1_100_000);
    assertEquals(1, av.timeline.jumps);
    // The old source's last picture, finished only now: still on its own time.
    assertEquals(1_040_000, av.video(1_040_000));
    // Then the next source's picture: on the new time, next to its sound.
    long picture = av.video(-19_000_000);
    assertTrue(Math.abs(picture - jumped) < 50_000);
    assertEquals(1, av.timeline.jumps);
  }

  // ------------------------------------------------------------ a live reload (seek), same reader

  /** [first], then the player's live reload (Pause/Play, a jump in the copy), then [second]. */
  private static FakeTrackOutput reloaded(
      Extractor extractor, FakeExtractorOutput output, byte[] first, byte[] second)
      throws IOException {
    extractor.init(output);
    byte[][] loads = {first, second};
    for (int i = 0; i < loads.length; i++) {
      if (i > 0) {
        extractor.seek(0, 0);
        output.clearTrackOutputs();
      }
      FakeExtractorInput input =
          new FakeExtractorInput.Builder()
              .setData(loads[i])
              .setSimulateUnknownLength(true)
              .setSimulatePartialReads(true)
              .build();
      PositionHolder position = new PositionHolder();
      while (extractor.read(input, position) != Extractor.RESULT_END_OF_INPUT) {}
    }
    return onlyTrack(output);
  }

  @Test
  public void aReloadOnAClockBelowTheFirst_startsAtZero() throws IOException {
    // LOG-8LZTYN: the provider's feed started over on a lower clock, then the stuck picture was
    // reloaded in place: 151 s and 164 s of still picture and an empty buffer. media3 keeps its
    // first clock base over a live reload, so every sample comes before 0, and the player
    // throws those away until the clock has caught up.
    byte[] first = connection(0x101, 90_000_000, FRAMES);
    byte[] lower = connection(0x101, 90_000_000 - 150 * 90_000, FRAMES);
    FakeTrackOutput alone =
        reloaded(new TsExtractor(), new FakeExtractorOutput(), first, lower);
    assertEquals(-150_000_000, alone.getSampleTimeUs(0), 1_000);

    StreamStats stats = new StreamStats(null);
    FakeTrackOutput track = reloaded(splicing(stats), new FakeExtractorOutput(), first, lower);
    assertEquals(0, track.getSampleTimeUs(0));
    assertContinuous(track, FRAMES);
    // Not a jump in the stream: the log doesn't count it as one.
    assertEquals(0, stats.tsJumps.get());
  }

  @Test
  public void aRealPlayerReloadedOnALowerClock_playsAtOnce() throws Exception {
    // ExoPlayer itself: the stuck picture's reload (a seek on a live stream = a new load from 0).
    assertTrue(playedSecondsAfterReload(true) > 10);
    // media3's own reader: nothing until the clock has caught up.
    assertEquals(0, playedSecondsAfterReload(false), 1);
  }

  /** Seconds of the second connection the player plays; its clock is 150 s below the first's. */
  private static double playedSecondsAfterReload(boolean splice) throws Exception {
    ScriptedLive upstream =
        new ScriptedLive(
            connection(0x101, 90_000_000, LONG),
            connection(0x101, 90_000_000 - 150 * 90_000, LONG));
    // Live: the first connection stays open with nothing more to say (a load that ended would let
    // the seek replay the buffer instead of loading again).
    upstream.hang = true;
    int[] played = {0};
    androidx.media3.test.utils.FakeRenderer renderer =
        new androidx.media3.test.utils.FakeRenderer(C.TRACK_TYPE_AUDIO) {
          @Override
          protected boolean shouldProcessBuffer(long bufferTimeUs, long playbackPositionUs) {
            // As media3's decoders do: samples before the reset position are never shown.
            if (bufferTimeUs - 1_000_000_000_000L >= 0) played[0]++;
            return true;
          }
        };
    // Moved by waitFor, not by itself: that ran minutes ahead of the loading thread.
    androidx.media3.test.utils.FakeClock clock =
        new androidx.media3.test.utils.FakeClock(/* isAutoAdvancing= */ false);
    androidx.media3.exoplayer.ExoPlayer player =
        new androidx.media3.test.utils.TestExoPlayerBuilder(
                androidx.test.core.app.ApplicationProvider.getApplicationContext())
            .setClock(clock)
            .setRenderers(renderer)
            .build();
    androidx.media3.extractor.ExtractorsFactory factory =
        new androidx.media3.extractor.DefaultExtractorsFactory();
    player.setMediaSource(
        new androidx.media3.exoplayer.source.ProgressiveMediaSource.Factory(
                () -> upstream, splice ? TsSplice.wrap(factory, null) : factory)
            .createMediaSource(androidx.media3.common.MediaItem.fromUri(LIVE_URL)));
    player.prepare();
    waitFor(player, clock, () -> player.getPlaybackState() == androidx.media3.common.Player.STATE_READY);
    player.play();
    // Mid-play, as on a box: a seek to where the player already is does nothing.
    waitFor(player, clock, () -> player.getCurrentPosition() > 1_000);
    played[0] = 0;
    player.seekTo(0);
    waitFor(player, clock, () -> player.getPlaybackState() == androidx.media3.common.Player.STATE_ENDED);
    player.release();
    assertEquals("loaded again after the seek", 2, upstream.positions.size());
    return played[0] * FRAME_TICKS / 90_000.0;
  }

  private static void waitFor(
      androidx.media3.exoplayer.ExoPlayer player,
      androidx.media3.test.utils.FakeClock clock,
      java.util.function.BooleanSupplier done)
      throws Exception {
    long until = System.currentTimeMillis() + 20_000;
    while (System.currentTimeMillis() < until
        && !done.getAsBoolean()
        && player.getPlayerError() == null) {
      org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle();
      Thread.sleep(3);
      clock.advanceTime(20);
    }
    if (player.getPlayerError() != null) throw player.getPlayerError();
    assertTrue("state " + player.getPlaybackState() + " pos " + player.getCurrentPosition() + " buf " + player.getBufferedPosition() + " loading " + player.isLoading() + " clock " + clock.elapsedRealtime() + " dur " + player.getDuration(), done.getAsBoolean());
  }

  @Test
  public void aLoopsSmallSteps_areNotedForTheSendLog_andLetThrough() {
    Av av = new Av();
    // Ordinary: keyframes every 8 frames, B frames out of order, sound every 20 ms.
    long[] order = {0, 120_000, 40_000, 80_000, 240_000, 160_000, 200_000, 280_000};
    for (long gop = 0; gop < 5; gop++) {
      for (int i = 0; i < order.length; i++) {
        long t = gop * 320_000 + order[i];
        if (i == 0) av.key(t);
        else av.video(t);
      }
    }
    for (long t = 0; t < 1_600_000; t += 20_000) av.audio(t);
    assertEquals("", av.stats.tsStepsText());
    // A seam: the sound 0.3 s later, the picture's next keyframe 0.12 s back.
    assertEquals(1_900_000, av.audio(1_900_000));
    assertEquals(1_440_000, av.key(1_440_000));
    assertEquals(
        "audio +0.32 s at 1.9 s | video -0.12 s at 1.4 s", av.stats.tsStepsText());
    assertEquals(0, av.timeline.jumps);
    // A few per stream, not a line for every seam of a night.
    for (int i = 2; i < 500; i++) av.audio(i * 1_900_000L);
    assertTrue(av.stats.tsStepsText().split("\\|").length <= 8);
  }

  @Test
  public void aReloadOnTheSameClock_keepsItsTimes() throws IOException {
    byte[] first = connection(0x101, 90_000_000, FRAMES);
    byte[] next = connection(0x101, 90_000_000 + 60 * 90_000, FRAMES);
    FakeTrackOutput track =
        reloaded(splicing(null), new FakeExtractorOutput(), first, next);
    assertEquals(60_000_000, track.getSampleTimeUs(0), 1_000);
    assertContinuous(track, FRAMES);
  }

  @Test
  public void afterAReloadBelowTheFirstClock_bothTracksShareTheMove() {
    Av av = new Av();
    for (long t = 0; t <= 1_000_000; t += 40_000) av.video(t);
    for (long t = 0; t <= 1_000_000; t += 20_000) av.audio(t);
    av.timeline.reset();
    // Picture and sound stay together; the sound that started a little earlier stays before it.
    assertEquals(0, av.video(-164_000_000));
    assertEquals(-200_000, av.audio(-164_200_000));
    assertEquals(40_000, av.video(-163_960_000));
    assertEquals(100_000, av.audio(-163_900_000));
    // The next reload decides for itself.
    av.timeline.reset();
    assertEquals(5_000_000, av.video(5_000_000));
    assertEquals(0, av.timeline.jumps);
  }

  // ------------------------------------------------------- our reopen: what the server resends

  /** ~15 s of audio: one connection of a live channel. */
  private static final int LONG = 700;

  /** One connection: PAT/PMT, then [frames] AAC frames from [pts] on [pid]. */
  private static byte[] connection(int pid, long pts, int frames) {
    Ts ts = new Ts();
    ts.pat(0, 0x1000).pmt(0x1000, 0, pid, 0x0F);
    for (int i = 0; i < frames; i++) ts.adts(pid, pts + i * FRAME_TICKS);
    return ts.bytes();
  }

  /** [connections] through one TsResend as the writer sees them: reopened before each next one. */
  private static byte[] throughResend(TsResend resend, byte[]... connections) {
    ByteArrayOutputStream out = new ByteArrayOutputStream();
    for (int c = 0; c < connections.length; c++) {
      if (c > 0) resend.reopened();
      byte[] data = connections[c];
      // Reads that split packets, as a socket does.
      for (int i = 0; i < data.length; i += 5000) {
        int n = Math.min(5000, data.length - i);
        byte[] buf = java.util.Arrays.copyOfRange(data, i, i + n);
        if (resend.filter(buf, 0, n)) {
          out.write(buf, 0, n);
        } else {
          out.write(resend.out(), 0, resend.outLen());
        }
      }
    }
    return out.toByteArray();
  }

  private static byte[] concat(byte[] a, byte[] b) {
    byte[] r = java.util.Arrays.copyOf(a, a.length + b.length);
    System.arraycopy(b, 0, r, a.length, b.length);
    return r;
  }

  @Test
  public void aReopenThatTheProviderResendsTwelveSecondsOf_isNotPlayedTwice() throws IOException {
    // LOG-7BAVZ6: the phone's connection dropped, ours reopened, and the provider's server
    // started the new connection 12 s back on the same clock.
    long lastA = 9_000_000 + (LONG - 1) * FRAME_TICKS;
    long startB = lastA - 562 * FRAME_TICKS; // 11.99 s: whole frames, the same clock
    byte[] a = connection(0x101, 9_000_000, LONG);
    byte[] b = connection(0x101, startB, LONG);

    // Before: TsSplice kept the times going, so the 12 s already heard came again.
    StreamStats before = new StreamStats(null);
    FakeTrackOutput repeated = onlyTrack(extract(splicing(before), concat(a, b), true));
    assertEquals(2 * LONG, repeated.getSampleCount());
    assertEquals(1, before.tsJumps.get());

    TsResend resend = new TsResend();
    StreamStats stats = new StreamStats(null);
    FakeTrackOutput track = onlyTrack(extract(splicing(stats), throughResend(resend, a, b), true));
    int resent = (int) ((lastA - startB) / FRAME_TICKS) + 1; // frames at or before lastA
    assertContinuous(track, 2 * LONG - resent);
    assertEquals("no jump for TsSplice to smooth", 0, stats.tsJumps.get());
    assertEquals(0, stats.tsSplices.get());
    assertEquals(12.0, resend.lastResent90k / 90_000.0, 0.02);
    assertTrue(!resend.holding());
  }

  @Test
  public void aReopenThatResendsNothing_losesNothing() throws IOException {
    long lastA = 9_000_000 + (LONG - 1) * FRAME_TICKS;
    TsResend resend = new TsResend();
    byte[] out =
        throughResend(resend, connection(0x101, 9_000_000, LONG),
            connection(0x101, lastA + FRAME_TICKS, FRAMES));
    assertContinuous(onlyTrack(extract(splicing(null), out, true)), LONG + FRAMES);
    assertEquals(0, resend.lastDroppedBytes);
  }

  @Test
  public void aSpliceWithAJumpBack_inTheSameConnection_stillContinuesAsBefore() throws IOException {
    // A source switch inside the connection (no reopen of ours): nothing is held.
    TsResend resend = new TsResend();
    byte[] data = spliced(0x101, 0x101, 9_000_000, 7_650_000);
    byte[] out = throughResend(resend, data);
    assertEquals(data.length, out.length);
    StreamStats stats = new StreamStats(null);
    assertContinuous(onlyTrack(extract(splicing(stats), out, true)), 2 * FRAMES);
    assertEquals(1, stats.tsJumps.get());
  }

  @Test
  public void aReopenOnAnotherClock_isKeptWhole_andSmoothedAsBefore() throws IOException {
    // The encoder restarted while we reconnected: 60 s back is no resend.
    long lastA = 9_000_000 + (LONG - 1) * FRAME_TICKS;
    TsResend resend = new TsResend();
    byte[] out =
        throughResend(resend, connection(0x101, 9_000_000, LONG),
            connection(0x101, lastA - 60 * 90_000, FRAMES));
    StreamStats stats = new StreamStats(null);
    assertContinuous(onlyTrack(extract(splicing(stats), out, true)), LONG + FRAMES);
    assertEquals(1, stats.tsJumps.get());
    assertEquals(0, resend.lastDroppedBytes);
  }

  @Test
  public void aReopenOnANewProgram_isKeptWhole() throws IOException {
    // Other PIDs after the reopen (a new program): never held, TsSplice follows it.
    long lastA = 9_000_000 + (LONG - 1) * FRAME_TICKS;
    TsResend resend = new TsResend();
    byte[] a = connection(0x101, 9_000_000, LONG);
    Ts b = new Ts();
    b.pat(1, 0x1001).pmt(0x1001, 1, 0x201, 0x0F);
    for (int i = 0; i < FRAMES; i++) b.adts(0x201, lastA - 5 * 90_000 + i * FRAME_TICKS);
    byte[] out = throughResend(resend, a, b.bytes());
    StreamStats stats = new StreamStats(null);
    assertContinuous(onlyTrack(extract(splicing(stats), out, true)), LONG + FRAMES);
    assertEquals(1, stats.tsSplices.get());
  }

  @Test
  public void notMpegTs_isNeverHeld() {
    // A radio's MP3 through the same source: bytes 0x47 here and there are no packets.
    byte[] mp3 = new byte[400_000];
    for (int i = 0; i < mp3.length; i++) mp3[i] = (byte) (i % 7 == 0 ? 0x47 : i * 31);
    TsResend resend = new TsResend();
    byte[] out = throughResend(resend, mp3, mp3);
    assertEquals(2 * mp3.length, out.length);
  }

  @Test
  public void liveRetry_withoutLivePause_dropsTheResentPartToo() throws IOException {
    // No Live pause: ExoPlayer's load retry reopens the same source into the same extractor.
    long lastA = 9_000_000 + (LONG - 1) * FRAME_TICKS;
    long startB = lastA - 8 * 90_000;
    byte[] a = connection(0x101, 9_000_000, LONG);
    byte[] b = connection(0x101, startB, LONG);
    StreamStats stats = new StreamStats(null);
    stats.allowReconnect = true;
    ScriptedLive upstream = new ScriptedLive(a, b);
    LiveReconnectDataSource source = new LiveReconnectDataSource(upstream, stats);
    ByteArrayOutputStream got = new ByteArrayOutputStream();
    byte[] buf = new byte[3000];
    source.open(new androidx.media3.datasource.DataSpec.Builder()
        .setUri(android.net.Uri.parse("http://example.com/live/u/p/1.ts")).build());
    long position = 0;
    while (true) {
      int n;
      try {
        n = source.read(buf, 0, buf.length);
      } catch (IOException e) {
        // The cut: the player reopens at the byte it reached.
        stats.bytes.set(position);
        source.close();
        source.open(new androidx.media3.datasource.DataSpec.Builder()
            .setUri(android.net.Uri.parse("http://example.com/live/u/p/1.ts"))
            .setPosition(position).build());
        continue;
      }
      if (n == C.RESULT_END_OF_INPUT) break;
      got.write(buf, 0, n);
      position += n;
    }
    StreamStats extracted = new StreamStats(null);
    FakeTrackOutput track = onlyTrack(extract(splicing(extracted), got.toByteArray(), true));
    int resent = (int) ((lastA - startB) / FRAME_TICKS) + 1;
    assertContinuous(track, 2 * LONG - resent);
    assertEquals(0, extracted.tsJumps.get());
  }

  @Test
  public void aRealPlayersRetryAfterACut_doesNotPlayTheResentPartAgain() throws Exception {
    // ExoPlayer itself, no Live pause: it reopens a live TS from position 0, not from the byte it
    // had reached, once what it buffered is played.
    long lastA = 9_000_000 + (LONG - 1) * FRAME_TICKS;
    long startB = lastA - 8 * 90_000;
    StreamStats stats = new StreamStats(null);
    stats.allowReconnect = true;
    ScriptedLive upstream =
        new ScriptedLive(connection(0x101, 9_000_000, LONG), connection(0x101, startB, LONG));
    androidx.media3.test.utils.FakeRenderer renderer =
        new androidx.media3.test.utils.FakeRenderer(C.TRACK_TYPE_AUDIO);
    androidx.media3.exoplayer.ExoPlayer player =
        new androidx.media3.test.utils.TestExoPlayerBuilder(
                androidx.test.core.app.ApplicationProvider.getApplicationContext())
            .setClock(new androidx.media3.test.utils.FakeClock(/* isAutoAdvancing= */ true))
            .setRenderers(renderer)
            .build();
    player.setMediaSource(
        new androidx.media3.exoplayer.source.ProgressiveMediaSource.Factory(
                () -> new LiveReconnectDataSource(upstream, stats),
                TsSplice.wrap(new androidx.media3.extractor.DefaultExtractorsFactory(), stats))
            .createMediaSource(androidx.media3.common.MediaItem.fromUri(LIVE_URL)));
    player.prepare();
    player.play();
    long until = System.currentTimeMillis() + 30_000;
    while (System.currentTimeMillis() < until
        && player.getPlaybackState() != androidx.media3.common.Player.STATE_ENDED
        && player.getPlayerError() == null) {
      org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle();
      Thread.sleep(5);
    }
    assertEquals(androidx.media3.common.Player.STATE_ENDED, player.getPlaybackState());
    player.release();
    assertEquals(java.util.Arrays.asList(0L, 0L), upstream.positions);
    int resent = (int) ((lastA - startB) / FRAME_TICKS) + 1;
    assertEquals(2 * LONG - resent, renderer.sampleBufferReadCount);
  }

  private static final String LIVE_URL = "http://example.com/live/u/p/1.ts";

  /** A live server: the first connection fails after its bytes, the next ends after its own. */
  private static final class ScriptedLive implements androidx.media3.datasource.DataSource {
    private final byte[][] connections;
    private int opened = -1;
    private int off;
    final java.util.List<Long> positions = new java.util.ArrayList<>();
    /** The first connections fail at their end (else they just end). */
    boolean cut = true;
    /** The first connections wait at their end until closed, as a live one does. */
    boolean hang;

    ScriptedLive(byte[]... connections) {
      this.connections = connections;
    }

    @Override
    public void addTransferListener(
        @androidx.annotation.NonNull androidx.media3.datasource.TransferListener l) {}

    @Override
    public long open(@androidx.annotation.NonNull androidx.media3.datasource.DataSpec spec) {
      opened++;
      off = 0;
      positions.add(spec.position);
      return C.LENGTH_UNSET;
    }

    @Override
    public int read(@androidx.annotation.NonNull byte[] buffer, int offset, int length)
        throws IOException {
      byte[] data = connections[opened];
      if (off >= data.length) {
        if (hang && opened < connections.length - 1) {
          try {
            Thread.sleep(60_000);
          } catch (InterruptedException e) {
            throw new java.io.InterruptedIOException();
          }
        }
        if (cut && opened < connections.length - 1) {
          throw new IOException("Software caused connection abort");
        }
        return C.RESULT_END_OF_INPUT;
      }
      int n = Math.min(length, data.length - off);
      System.arraycopy(data, off, buffer, offset, n);
      off += n;
      return n;
    }

    @androidx.annotation.Nullable
    @Override
    public android.net.Uri getUri() {
      return android.net.Uri.parse(LIVE_URL);
    }

    @Override
    public void close() {}
  }

  /** TS packets: PAT, PMT (one stream), ADTS audio in PES. */
  private static final class Ts {
    private final ByteArrayOutputStream out = new ByteArrayOutputStream();
    final android.util.SparseIntArray cc = new android.util.SparseIntArray();

    byte[] bytes() {
      return out.toByteArray();
    }

    private int nextCc(int pid) {
      int c = cc.get(pid, 0);
      cc.put(pid, (c + 1) & 0xF);
      return c;
    }

    private void psi(int pid, byte[] section) {
      byte[] p = new byte[188];
      java.util.Arrays.fill(p, (byte) 0xFF);
      p[0] = 0x47;
      p[1] = (byte) (0x40 | (pid >> 8));
      p[2] = (byte) pid;
      p[3] = (byte) (0x10 | nextCc(pid));
      p[4] = 0; // pointer_field
      System.arraycopy(section, 0, p, 5, section.length);
      out.write(p, 0, 188);
    }

    private static byte[] withCrc(byte[] body) {
      int crc = Util.crc32(body, 0, body.length, 0xFFFFFFFF);
      byte[] s = java.util.Arrays.copyOf(body, body.length + 4);
      s[body.length] = (byte) (crc >> 24);
      s[body.length + 1] = (byte) (crc >> 16);
      s[body.length + 2] = (byte) (crc >> 8);
      s[body.length + 3] = (byte) crc;
      return s;
    }

    Ts pat(int version, int pmtPid) {
      byte[] body = {
        0x00, (byte) 0xB0, 13, 0x00, 0x01, (byte) (0xC1 | (version << 1)), 0x00, 0x00,
        0x00, 0x01, (byte) (0xE0 | (pmtPid >> 8)), (byte) pmtPid
      };
      psi(0, withCrc(body));
      return this;
    }

    Ts pmt(int pmtPid, int version, int esPid, int streamType) {
      byte[] body = {
        0x02, (byte) 0xB0, 18, 0x00, 0x01, (byte) (0xC1 | (version << 1)), 0x00, 0x00,
        (byte) (0xE0 | (esPid >> 8)), (byte) esPid, (byte) 0xF0, 0x00,
        (byte) streamType, (byte) (0xE0 | (esPid >> 8)), (byte) esPid, (byte) 0xF0, 0x00
      };
      psi(pmtPid, withCrc(body));
      return this;
    }

    /** One PES with one MPEG-1 Layer II frame (32 kbit/s, 48 kHz, mono: 96 bytes) at [pts]. */
    Ts mp2(int pid, long pts) {
      byte[] frame = new byte[96];
      frame[0] = (byte) 0xFF;
      frame[1] = (byte) 0xFD;
      frame[2] = (byte) 0x14;
      frame[3] = (byte) 0xC0;
      return pes(pid, pts, frame);
    }

    /** One PES with one ADTS frame (AAC LC, 48 kHz, stereo) at [pts]. */
    Ts adts(int pid, long pts) {
      int frame = 7 + 16;
      byte[] adts = new byte[frame];
      adts[0] = (byte) 0xFF;
      adts[1] = (byte) 0xF1;
      adts[2] = (byte) 0x4C;
      adts[3] = (byte) (0x80 | ((frame >> 11) & 0x3));
      adts[4] = (byte) (frame >> 3);
      adts[5] = (byte) (((frame & 0x7) << 5) | 0x1F);
      adts[6] = (byte) 0xFC;
      return pes(pid, pts, adts);
    }

    private Ts pes(int pid, long pts, byte[] adts) {
      int frame = adts.length;
      int pesLength = 3 + 5 + frame;
      byte[] pes = new byte[6 + pesLength];
      pes[2] = 0x01;
      pes[3] = (byte) 0xC0;
      pes[4] = (byte) (pesLength >> 8);
      pes[5] = (byte) pesLength;
      pes[6] = (byte) 0x80;
      pes[7] = (byte) 0x80;
      pes[8] = 5;
      pes[9] = (byte) (0x21 | ((pts >> 29) & 0x0E));
      pes[10] = (byte) (pts >> 22);
      pes[11] = (byte) (((pts >> 14) & 0xFE) | 1);
      pes[12] = (byte) (pts >> 7);
      pes[13] = (byte) (((pts << 1) & 0xFE) | 1);
      System.arraycopy(adts, 0, pes, 14, frame);
      byte[] p = new byte[188];
      p[0] = 0x47;
      p[1] = (byte) (0x40 | (pid >> 8));
      p[2] = (byte) pid;
      p[3] = (byte) (0x30 | nextCc(pid));
      int stuffing = 188 - 4 - 1 - pes.length;
      p[4] = (byte) stuffing;
      if (stuffing > 0) {
        p[5] = 0x00;
        for (int i = 6; i < 5 + stuffing; i++) p[i] = (byte) 0xFF;
      }
      System.arraycopy(pes, 0, p, 5 + stuffing, pes.length);
      out.write(p, 0, 188);
      return this;
    }
  }
}
