// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// VesperTV's own file: GNU GPL v3 with the App Store exception, not BSD (see
// LICENSE-VESPERTV.md in the video_player_android folder).
package io.flutter.plugins.videoplayer;

import static org.junit.Assert.assertArrayEquals;
import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertThrows;
import static org.junit.Assert.assertTrue;

import android.net.Uri;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.OptIn;
import androidx.media3.common.C;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.datasource.DataSource;
import androidx.media3.datasource.DataSpec;
import androidx.media3.datasource.TransferListener;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.util.Collections;
import java.util.List;
import java.util.Map;
import java.util.Random;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.RobolectricTestRunner;

/**
 * ReadAhead: a big movie file downloads over several connections into a memory ring
 * (owner's Homatics, 2026-11-21: a 65 Mbit/s remux froze when its source slowed for minutes;
 * a 94.5 GB / 80 Mbit/s one got 41-65 Mbit/s on one connection).
 */
@RunWith(RobolectricTestRunner.class)
@OptIn(markerClass = UnstableApi.class)
public class ReadAheadTest {
  private static final Uri FILE = Uri.parse("https://example.com/movie.mkv");
  private static final int SIZE = 1 << 20;
  private static final long WINDOW = 64 * 1024;
  private static final long KEEP = 4 * 1024;

  private final byte[] data = new byte[SIZE];

  {
    new Random(7).nextBytes(data);
  }

  /** The network: every open's position, opens that fail first, speed limits (bytes/s). */
  private final List<Long> fetchOpens = new CopyOnWriteArrayList<>();
  private final AtomicInteger failOpens = new AtomicInteger();
  private volatile long perConnectionRate;
  private volatile long sharedRate;
  /** A download connection blocks here until closed, then throws as media3's sources do. */
  private volatile long hangAt = -1;
  private final CountDownLatch hanging = new CountDownLatch(1);
  /** Thrown by the next download read (once). */
  private final AtomicReference<Throwable> breakRead = new AtomicReference<>();
  private final Object shared = new Object();
  /** A source whose speed changes over time (bytes/s per period), like a CDN with dips. */
  private volatile long[] dipRates;
  private volatile long dipPeriodMs;
  private volatile long dipStartNs;
  private long sharedStartNs;
  private long sharedBytes;

  private final class Memory implements DataSource {
    private final List<Long> opens;
    private final boolean canFail;
    private long pos;
    private long startNs;
    private long bytes;
    volatile boolean closed = true;

    Memory(List<Long> opens, boolean canFail) {
      this.opens = opens;
      this.canFail = canFail;
    }

    @Override
    public void addTransferListener(@NonNull TransferListener transferListener) {}

    @Override
    public long open(@NonNull DataSpec spec) throws IOException {
      opens.add(spec.position);
      if (canFail && failOpens.getAndUpdate(n -> Math.max(0, n - 1)) > 0) {
        throw new IOException("server busy");
      }
      pos = spec.position;
      closed = false;
      startNs = System.nanoTime();
      bytes = 0;
      long left = SIZE - pos;
      return spec.length == C.LENGTH_UNSET ? left : Math.min(left, spec.length);
    }

    @Override
    public int read(@NonNull byte[] buffer, int offset, int length) throws IOException {
      if (closed) throw new IOException("closed");
      if (canFail) {
        Throwable broken = breakRead.getAndSet(null);
        if (broken instanceof RuntimeException) throw (RuntimeException) broken;
        if (broken instanceof Error) throw (Error) broken;
        if (hangAt >= 0 && pos >= hangAt) {
          hanging.countDown();
          while (!closed) {
            Thread.yield();
          }
          throw new NullPointerException("dataSpec is null after close");
        }
      }
      if (pos >= SIZE) return C.RESULT_END_OF_INPUT;
      int n = (int) Math.min(Math.min(length, 8192), SIZE - pos);
      long dueNs = 0;
      if (perConnectionRate > 0) {
        bytes += n;
        dueNs = startNs + bytes * 1_000_000_000L / perConnectionRate;
      }
      if (sharedRate > 0) {
        synchronized (shared) {
          if (sharedStartNs == 0) sharedStartNs = System.nanoTime();
          sharedBytes += n;
          dueNs = Math.max(dueNs, sharedStartNs + sharedBytes * 1_000_000_000L / sharedRate);
        }
      }
      long[] dips = dipRates;
      if (dips != null) {
        long rate = dips[(int) (((System.nanoTime() - dipStartNs) / 1_000_000 / dipPeriodMs)
            % dips.length)];
        dueNs = Math.max(dueNs, System.nanoTime() + n * 1_000_000_000L / rate);
      }
      long waitNs = dueNs - System.nanoTime();
      if (waitNs > 0) {
        try {
          Thread.sleep(waitNs / 1_000_000, (int) (waitNs % 1_000_000));
        } catch (InterruptedException e) {
          throw new IOException(e);
        }
      }
      System.arraycopy(data, (int) pos, buffer, offset, n);
      pos += n;
      return n;
    }

    @Nullable
    @Override
    public Uri getUri() {
      return FILE;
    }

    @NonNull
    @Override
    public Map<String, List<String>> getResponseHeaders() {
      return Collections.emptyMap();
    }

    @Override
    public void close() {
      closed = true;
    }
  }

  private final List<Long> directOpens = new CopyOnWriteArrayList<>();

  private ReadAhead readAhead(Uri uri) {
    ReadAhead.Tuning t = new ReadAhead.Tuning();
    t.windowBytes = WINDOW;
    t.blockBytes = 4 * 1024;
    t.keepBehindBytes = KEEP;
    t.waitGapBytes = 16 * 1024;
    t.segmentBytes = 8 * 1024;
    t.sampleMs = 300;
    t.noGainPauseMs = 60_000;
    t.retryDelaysMs = new long[] {10, 10, 10};
    return new ReadAhead(() -> new Memory(fetchOpens, true), uri, t);
  }

  private ReadAhead readAhead() {
    return readAhead(FILE);
  }

  /** A ring of [window] bytes that may shrink down to [min]. */
  private ReadAhead readAhead(long window, long min) {
    ReadAhead.Tuning t = new ReadAhead.Tuning();
    t.windowBytes = window;
    t.minWindowBytes = min;
    t.blockBytes = 4 * 1024;
    t.keepBehindBytes = KEEP;
    t.waitGapBytes = 16 * 1024;
    t.segmentBytes = 8 * 1024;
    t.sampleMs = 300;
    t.noGainPauseMs = 60_000;
    t.retryDelaysMs = new long[] {10, 10, 10};
    return new ReadAhead(() -> new Memory(fetchOpens, true), FILE, t);
  }

  /** Waits until the download stops moving ahead (the ring full). */
  private static long waitFull(ReadAhead ra) throws InterruptedException {
    long ahead = -1;
    for (int i = 0; i < 200; i++) {
      Thread.sleep(20);
      long now = ra.bytesAhead();
      if (now == ahead && now > 0) break;
      ahead = now;
    }
    return ahead;
  }

  @Test(timeout = 20_000)
  public void shrinkingWhilePlayingKeepsEveryByteAndGivesMemoryBack() throws Exception {
    ReadAhead ra = readAhead(256 * 1024, 32 * 1024);
    assertNull(ra.arm());
    ReadAheadDataSource ds = source(ra);
    ds.open(at(0, C.LENGTH_UNSET));
    byte[] first = read(ds, 50_000);
    long ahead = waitFull(ra);
    assertTrue("downloaded ahead first: " + ahead, ahead > 128 * 1024);
    long held = ra.heldBytes();
    assertTrue("the ring holds memory: " + held, held >= 200 * 1024);
    // Android: memory low.
    ra.shrinkTo(32 * 1024, "test");
    assertEquals(32 * 1024, ra.limitBytes());
    assertTrue("memory given back at once: " + ra.heldBytes() + " of " + held,
        ra.heldBytes() <= 48 * 1024);
    assertTrue(ra.note(), ra.note().endsWith(": test"));
    // The player reads on: every byte, in order, and never from the network itself.
    byte[] rest = read(ds, Integer.MAX_VALUE);
    byte[] all = new byte[first.length + rest.length];
    System.arraycopy(first, 0, all, 0, first.length);
    System.arraycopy(rest, 0, all, first.length, rest.length);
    assertArrayEquals(data, all);
    assertTrue(directOpens.isEmpty());
    assertEquals("a shrink isn't a seek", 0, ra.restarts());
    assertTrue("stays small: " + ra.heldBytes(), ra.heldBytes() <= 48 * 1024);
    ds.close();
    ra.release();
    assertEquals(0, ra.heldBytes());
  }

  @Test(timeout = 20_000)
  public void neverShrinksUnderItsFloor() throws Exception {
    ReadAhead ra = readAhead(256 * 1024, 64 * 1024);
    ra.arm();
    ra.shrinkTo(4 * 1024, "test");
    assertEquals(64 * 1024, ra.limitBytes());
    ra.release();
  }

  /**
   * A source that's fast enough on average but dips (Vimu plays the same file on the same box):
   * the bigger ring rides out the dips the small one froze in.
   */
  @Test(timeout = 30_000)
  public void aBiggerRingRidesOutTheSourcesDips() throws Exception {
    long small = stalledMs(16 * 1024);
    long big = stalledMs(512 * 1024);
    System.out.println("dips: 16 KB ring froze " + small + " ms, 512 KB ring " + big + " ms");
    assertTrue("the small ring froze in the dips: " + small + " ms", small > 300);
    assertTrue("the big one hardly: " + big + " ms (small " + small + " ms)", big < small / 4);
  }

  /** Plays 600 KB at 200 KB/s from a source alternating 800 and 40 KB/s every 600 ms. */
  private long stalledMs(long window) throws Exception {
    fetchOpens.clear();
    dipRates = new long[] {800 * 1024, 40 * 1024};
    dipPeriodMs = 600;
    dipStartNs = System.nanoTime();
    ReadAhead ra = readAhead(window, window);
    ra.arm();
    ReadAheadDataSource ds = source(ra);
    ds.open(at(0, C.LENGTH_UNSET));
    // Like the player: it starts once a little is in.
    Thread.sleep(300);
    long stalled = 0;
    long start = System.nanoTime();
    long played = 0;
    byte[] buf = new byte[8 * 1024];
    while (played < 600 * 1024) {
      long t0 = System.nanoTime();
      int n = ds.read(buf, 0, buf.length);
      long tookMs = (System.nanoTime() - t0) / 1_000_000;
      if (tookMs > 40) stalled += tookMs;
      played += n;
      // The picture's pace: 200 KB/s.
      long dueNs = start + played * 1_000_000_000L / (200 * 1024) + stalled * 1_000_000;
      long waitNs = dueNs - System.nanoTime();
      if (waitNs > 0) Thread.sleep(waitNs / 1_000_000, (int) (waitNs % 1_000_000));
    }
    ds.close();
    ra.release();
    dipRates = null;
    return stalled;
  }

  private ReadAheadDataSource source(ReadAhead ra) {
    return new ReadAheadDataSource(() -> new Memory(directOpens, false), ra);
  }

  private static DataSpec at(long position, long length) {
    return new DataSpec.Builder().setUri(FILE).setPosition(position).setLength(length).build();
  }

  /** Reads [count] bytes (or to the end) in uneven chunks; [onRead] after each. */
  private static byte[] read(DataSource ds, int count, @Nullable Runnable onRead)
      throws IOException {
    ByteArrayOutputStream out = new ByteArrayOutputStream();
    byte[] buf = new byte[10_000];
    Random r = new Random(3);
    while (out.size() < count) {
      int n = ds.read(buf, 0, Math.min(1 + r.nextInt(buf.length), count - out.size()));
      if (n == C.RESULT_END_OF_INPUT) break;
      out.write(buf, 0, n);
      if (onRead != null) onRead.run();
    }
    return out.toByteArray();
  }

  private static byte[] read(DataSource ds, int count) throws IOException {
    return read(ds, count, null);
  }

  private byte[] slice(int from, int count) {
    byte[] out = new byte[count];
    System.arraycopy(data, from, out, 0, count);
    return out;
  }

  @Test(timeout = 20_000)
  public void theWholeFileComesThroughTheRingInOrder() throws IOException {
    ReadAhead ra = readAhead();
    assertNull(ra.arm());
    ReadAheadDataSource ds = source(ra);
    ds.open(at(0, C.LENGTH_UNSET));
    assertArrayEquals(data, read(ds, Integer.MAX_VALUE));
    assertTrue("the player never used the network itself", directOpens.isEmpty());
    assertEquals(0, ra.restarts());
    ds.close();
    ra.release();
  }

  @Test(timeout = 20_000)
  public void theDownloadStaysAWindowAheadOfThePlayer() throws Exception {
    ReadAhead ra = readAhead();
    ra.arm();
    ReadAheadDataSource ds = source(ra);
    ds.open(at(0, C.LENGTH_UNSET));
    read(ds, 1000);
    long ahead = -1;
    for (int i = 0; i < 100; i++) {
      Thread.sleep(20);
      long now = ra.bytesAhead();
      if (now == ahead) break;
      ahead = now;
    }
    assertTrue("downloaded ahead: " + ahead, ahead > WINDOW / 2);
    assertTrue("never past the window: " + ahead, ahead <= WINDOW - KEEP);
    ds.close();
    ra.release();
  }

  @Test(timeout = 20_000)
  public void aFarSeekStartsTheDownloadOverThere() throws IOException {
    ReadAhead ra = readAhead();
    ra.arm();
    ReadAheadDataSource ds = source(ra);
    ds.open(at(0, C.LENGTH_UNSET));
    read(ds, 5000);
    ds.close();
    assertEquals(SIZE - 600_000, ds.open(at(600_000, C.LENGTH_UNSET)));
    assertArrayEquals(slice(600_000, 50_000), read(ds, 50_000));
    assertEquals(1, ra.restarts());
    assertTrue(fetchOpens.toString(), fetchOpens.contains(600_000L));
    assertTrue(directOpens.isEmpty());
    ds.close();
    ra.release();
  }

  @Test(timeout = 20_000)
  public void aShortProbeOutsideTheDownloadReadsTheNetworkDirectly() throws IOException {
    ReadAhead ra = readAhead();
    ra.arm();
    ReadAheadDataSource ds = source(ra);
    ds.open(at(0, C.LENGTH_UNSET));
    read(ds, 5000);
    ds.close();
    // An index near the end of the file (MKV cues): read, not a reason to start over.
    assertEquals(1000, ds.open(at(900_000, 1000)));
    assertArrayEquals(slice(900_000, 1000), read(ds, Integer.MAX_VALUE));
    ds.close();
    assertEquals(List.of(900_000L), directOpens);
    assertEquals(0, ra.restarts());
    ra.release();
  }

  @Test(timeout = 20_000)
  public void switchedOnMidReadTheSameConnectionCarriesOn() throws IOException {
    ReadAhead ra = readAhead();
    ReadAheadDataSource ds = source(ra);
    ds.open(at(0, C.LENGTH_UNSET));
    byte[] first = read(ds, 10_000);
    assertNull(ra.arm());
    byte[] rest = read(ds, Integer.MAX_VALUE);
    ByteArrayOutputStream all = new ByteArrayOutputStream();
    all.write(first);
    all.write(rest);
    assertArrayEquals(data, all.toByteArray());
    // No reconnect: the player's own connection became the download.
    assertEquals(List.of(0L), directOpens);
    assertTrue(fetchOpens.toString(), fetchOpens.isEmpty());
    ds.close();
    ra.release();
  }

  @Test(timeout = 20_000)
  public void aFailedDownloadIsRetried() throws IOException {
    failOpens.set(2);
    ReadAhead ra = readAhead();
    ra.arm();
    ReadAheadDataSource ds = source(ra);
    ds.open(at(0, C.LENGTH_UNSET));
    assertArrayEquals(data, read(ds, Integer.MAX_VALUE));
    assertNotNull(ra.note());
    assertTrue(ra.note(), ra.note().contains("retry 2"));
    ds.close();
    ra.release();
  }

  @Test(timeout = 20_000)
  public void switchedOffMidReadTheNetworkTakesOver() throws IOException {
    ReadAhead ra = readAhead();
    ra.arm();
    ReadAheadDataSource ds = source(ra);
    ds.open(at(0, C.LENGTH_UNSET));
    byte[] first = read(ds, 30_000);
    ra.release();
    assertFalse(ra.isArmed());
    byte[] rest = read(ds, Integer.MAX_VALUE);
    ByteArrayOutputStream all = new ByteArrayOutputStream();
    all.write(first);
    all.write(rest);
    assertArrayEquals(data, all.toByteArray());
    assertEquals(List.of(30_000L), directOpens);
    ds.close();
  }

  @Test(timeout = 30_000)
  public void aSlowConnectionGetsCompanyAndTheBytesStillComeInOrder() throws IOException {
    // Each connection is limited (as a long route limits one stream): two go twice as fast.
    perConnectionRate = 400 * 1024;
    ReadAhead ra = readAhead();
    ra.setNeededMbps(30);
    ra.arm();
    ReadAheadDataSource ds = source(ra);
    ds.open(at(0, C.LENGTH_UNSET));
    int[] most = {0};
    byte[] got = read(ds, Integer.MAX_VALUE, () -> most[0] = Math.max(most[0], ra.connections()));
    assertArrayEquals(data, got);
    assertTrue("connections: " + most[0] + ", " + ra.note(), most[0] >= 2);
    ds.close();
    ra.release();
  }

  @Test(timeout = 30_000)
  public void aOneConnectionSubscriptionNeverGetsASecond() throws IOException {
    // LOG-88RB32 / owner: a second connection on a 1-connection account cuts the first.
    perConnectionRate = 400 * 1024;
    ReadAhead ra = readAhead();
    ra.setNeededMbps(30);
    ra.setMaxConnections(1);
    ra.arm();
    ReadAheadDataSource ds = source(ra);
    ds.open(at(0, C.LENGTH_UNSET));
    int[] most = {0};
    byte[] got = read(ds, Integer.MAX_VALUE, () -> most[0] = Math.max(most[0], ra.connections()));
    assertArrayEquals(data, got);
    assertEquals("connections: " + most[0] + ", " + ra.note(), 1, most[0]);
    ds.close();
    ra.release();
  }

  @Test(timeout = 30_000)
  public void aConnectionThatBringsNoGainIsDropped() throws IOException {
    // The server's total is the limit: a second connection adds nothing.
    sharedRate = 400 * 1024;
    ReadAhead ra = readAhead();
    ra.setNeededMbps(30);
    ra.arm();
    ReadAheadDataSource ds = source(ra);
    ds.open(at(0, C.LENGTH_UNSET));
    assertArrayEquals(data, read(ds, Integer.MAX_VALUE));
    assertNotNull(ra.note());
    assertTrue(ra.note(), ra.note().contains("no gain"));
    assertEquals(1, ra.connections());
    ds.close();
    ra.release();
  }

  /** Runs [body], waits for the download threads to end; returns what escaped any thread. */
  private static List<Throwable> uncaughtIn(Body body) throws Exception {
    List<Throwable> uncaught = new CopyOnWriteArrayList<>();
    Thread.UncaughtExceptionHandler before = Thread.getDefaultUncaughtExceptionHandler();
    Thread.setDefaultUncaughtExceptionHandler((thread, e) -> uncaught.add(e));
    try {
      body.run();
      for (Thread thread : Thread.getAllStackTraces().keySet()) {
        if (thread.getName().startsWith("VesperReadAhead")) thread.join(5_000);
      }
    } finally {
      Thread.setDefaultUncaughtExceptionHandler(before);
    }
    return uncaught;
  }

  private interface Body {
    void run() throws Exception;
  }

  @Test(timeout = 20_000)
  public void switchedOffWhileADownloadReadsNothingEscapes() throws Exception {
    // Owner's Homatics, LOG-R9AZZH: the close from another thread ended the app.
    hangAt = 32 * 1024;
    List<Throwable> uncaught =
        uncaughtIn(
            () -> {
              ReadAhead ra = readAhead();
              ra.arm();
              ReadAheadDataSource ds = source(ra);
              ds.open(at(0, C.LENGTH_UNSET));
              read(ds, 5000);
              assertTrue(hanging.await(5, TimeUnit.SECONDS));
              ra.release();
              ds.close();
            });
    assertEquals(Collections.emptyList(), uncaught);
  }

  @Test(timeout = 20_000)
  public void aSeekWhileADownloadReadsStartsOverThere() throws Exception {
    hangAt = 32 * 1024;
    List<Throwable> uncaught =
        uncaughtIn(
            () -> {
              ReadAhead ra = readAhead();
              ra.arm();
              ReadAheadDataSource ds = source(ra);
              ds.open(at(0, C.LENGTH_UNSET));
              read(ds, 5000);
              ds.close();
              assertTrue(hanging.await(5, TimeUnit.SECONDS));
              hangAt = -1;
              ds.open(at(600_000, C.LENGTH_UNSET));
              assertArrayEquals(slice(600_000, 50_000), read(ds, 50_000));
              ds.close();
              ra.release();
            });
    assertEquals(Collections.emptyList(), uncaught);
  }

  @Test(timeout = 20_000)
  public void aRuntimeExceptionFromTheNetworkIsRetried() throws Exception {
    breakRead.set(new IllegalStateException("broken connection"));
    List<Throwable> uncaught =
        uncaughtIn(
            () -> {
              ReadAhead ra = readAhead();
              ra.arm();
              ReadAheadDataSource ds = source(ra);
              ds.open(at(0, C.LENGTH_UNSET));
              assertArrayEquals(data, read(ds, Integer.MAX_VALUE));
              assertTrue(ra.note(), ra.note().contains("IllegalStateException, retry 1"));
              ds.close();
              ra.release();
            });
    assertEquals(Collections.emptyList(), uncaught);
  }

  @Test(timeout = 20_000)
  public void anErrorInADownloadReachesThePlayerNotTheApp() throws Exception {
    breakRead.set(new OutOfMemoryError("test"));
    List<Throwable> uncaught =
        uncaughtIn(
            () -> {
              ReadAhead ra = readAhead();
              ra.arm();
              ReadAheadDataSource ds = source(ra);
              ds.open(at(0, C.LENGTH_UNSET));
              assertThrows(IOException.class, () -> read(ds, Integer.MAX_VALUE));
              // The player's retry: a new open starts the download over.
              ds.close();
              ds.open(at(0, C.LENGTH_UNSET));
              assertArrayEquals(data, read(ds, Integer.MAX_VALUE));
              ds.close();
              ra.release();
            });
    assertEquals(Collections.emptyList(), uncaught);
  }

  @Test
  public void aFileAlreadyOnThisDeviceStaysOff() {
    ReadAhead ra = readAhead(Uri.parse("http://127.0.0.1:8080/share/movie.mkv"));
    assertEquals("already on this device", ra.arm());
    assertFalse(ra.isArmed());
  }
}
