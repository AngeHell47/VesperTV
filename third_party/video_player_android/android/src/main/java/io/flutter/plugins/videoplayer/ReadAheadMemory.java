// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// VesperTV's own file: GNU GPL v3 with the App Store exception, not BSD (see
// LICENSE-VESPERTV.md in the video_player_android folder).
// VesperTV patch: how much memory the read-ahead ring may take (ReadAhead).
package io.flutter.plugins.videoplayer;

import android.app.Activity;
import android.app.ActivityManager;
import android.app.Application;
import android.content.ComponentCallbacks2;
import android.content.Context;
import android.content.res.Configuration;
import android.os.Build;
import android.os.Bundle;
import android.os.SystemClock;
import android.util.Log;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.VisibleForTesting;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Locale;
import java.util.Set;
import java.util.WeakHashMap;

/**
 * The read-ahead ring's size, from the memory the box really has free when a movie starts
 * (Kal-el23's Shield Pro clients, 2026-12-13: big files froze where Vimu, on the same box and
 * file, didn't; owner: size it on 100 GB remuxes, ~111 Mbit/s, 60 s or more where the memory
 * is there). The ring is native memory ({@code SharedMemory}, Android 8.1+): Android's direct
 * buffers live in the Java heap (ART's non-movable space), next to the player's own 256 MB
 * buffer, so the old 64 MB ring shared the ~512 MB heap with it.
 *
 * <p>Gives memory back: Android's trim callbacks (the app left: 64 MB), and a check every few
 * seconds while it downloads (Android 14 no longer sends the "running low" callbacks): free
 * memory under twice Android's low-memory line halves the ring, down to 64 MB; healthy again and
 * on screen, it grows back to its size.
 */
public final class ReadAheadMemory {
  private ReadAheadMemory() {}

  private static final String TAG = "VesperReadAhead";
  private static final long MB = 1L << 20;

  /** The ring every box gets (today's), and what it shrinks to. */
  static final long BASE_BYTES = 64 * MB;

  /** At most this, whatever is free (~75 s of a 111 Mbit/s remux). */
  static final long MAX_BYTES = 1024 * MB;

  /** Boxes under this much RAM keep the 64 MB ring (BufferBudget's small devices). */
  static final long SMALL_RAM_BYTES = 2_500 * MB;

  /** Rounded down to this (the ring's segments). */
  static final long STEP_BYTES = 8 * MB;

  /** The ring's size for a box, and the numbers that chose it (Send log). */
  static final class Plan {
    final long ringBytes;
    final boolean nativeMemory;
    final long totalBytes;
    final long freeBytes;
    final long keepBytes;
    @NonNull final String why;

    Plan(long ringBytes, boolean nativeMemory, long totalBytes, long freeBytes, long keepBytes,
        @NonNull String why) {
      this.ringBytes = ringBytes;
      this.nativeMemory = nativeMemory;
      this.totalBytes = totalBytes;
      this.freeBytes = freeBytes;
      this.keepBytes = keepBytes;
      this.why = why;
    }
  }

  /**
   * The ring for a box with [total] RAM, [free] of it available now (ActivityManager's availMem)
   * and Android's low-memory line [threshold]. What stays free for everything else after the
   * ring: three times that line, at least a fifth of the RAM. The ring: what is left over, at
   * most a quarter of the RAM and {@link #MAX_BYTES}, never under 64 MB.
   */
  @VisibleForTesting
  static Plan plan(long total, long free, long threshold, boolean lowRam, int sdk) {
    boolean nativeOk = sdk >= Build.VERSION_CODES.O_MR1;
    long keep = Math.max(3 * threshold, total / 5);
    if (!nativeOk) {
      return new Plan(BASE_BYTES, false, total, free, keep, "Android " + sdk + " (before 8.1)");
    }
    if (lowRam || total < SMALL_RAM_BYTES) {
      return new Plan(BASE_BYTES, true, total, free, keep, "a small box");
    }
    long spare = free - keep;
    long ring = Math.min(Math.min(spare, total / 4), MAX_BYTES);
    ring = ring / STEP_BYTES * STEP_BYTES;
    if (ring <= BASE_BYTES) {
      return new Plan(BASE_BYTES, true, total, free, keep, "little memory free");
    }
    String why;
    if (ring >= MAX_BYTES) {
      why = "its most";
    } else if (total / 4 <= spare) {
      why = "a quarter of the memory";
    } else {
      why = "the memory free";
    }
    return new Plan(ring, true, total, free, keep, why);
  }

  @Nullable private static ActivityManager activityManager;
  private static boolean hooked;
  /** VesperTV on screen (an activity resumed since the last "UI hidden"). */
  private static volatile boolean visible = true;

  /** Rings armed now: a trim shrinks them. */
  private static final Set<ReadAhead> rings = Collections.newSetFromMap(new WeakHashMap<>());

  /** The plugin, once: Android's memory callbacks. */
  static synchronized void init(@Nullable Context context) {
    Context app = context == null ? null : context.getApplicationContext();
    if (app == null) app = context;
    // No context (unit tests' mocked binding): rings keep today's 64 MB, no callbacks.
    if (app == null) return;
    activityManager = (ActivityManager) app.getSystemService(Context.ACTIVITY_SERVICE);
    if (hooked) return;
    hooked = true;
    app.registerComponentCallbacks(
        new ComponentCallbacks2() {
          @Override
          public void onTrimMemory(int level) {
            trim(level);
          }

          @Override
          public void onConfigurationChanged(@NonNull Configuration newConfig) {}

          @Override
          public void onLowMemory() {
            shrinkAll(BASE_BYTES, "Android: memory low");
          }
        });
    if (app instanceof Application) {
      ((Application) app)
          .registerActivityLifecycleCallbacks(
              new Application.ActivityLifecycleCallbacks() {
                @Override
                public void onActivityResumed(@NonNull Activity activity) {
                  visible = true;
                }

                @Override
                public void onActivityCreated(@NonNull Activity a, @Nullable Bundle b) {}

                @Override
                public void onActivityStarted(@NonNull Activity a) {}

                @Override
                public void onActivityPaused(@NonNull Activity a) {}

                @Override
                public void onActivityStopped(@NonNull Activity a) {}

                @Override
                public void onActivitySaveInstanceState(@NonNull Activity a, @NonNull Bundle b) {}

                @Override
                public void onActivityDestroyed(@NonNull Activity a) {}
              });
    }
  }

  /** The ring for a movie starting now; 64 MB in the Java heap when nothing is known. */
  @NonNull
  static Plan planNow() {
    ActivityManager am = activityManager;
    if (am == null) {
      return new Plan(BASE_BYTES, Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1, 0, 0, 0,
          "memory unknown");
    }
    ActivityManager.MemoryInfo mi = new ActivityManager.MemoryInfo();
    am.getMemoryInfo(mi);
    return plan(mi.totalMem, mi.availMem, mi.threshold, am.isLowRamDevice(),
        Build.VERSION.SDK_INT);
  }

  /** How a ring sees the box now ({@link #check}). */
  enum Pressure { HEALTHY, TIGHT, ROOM }

  private static long lastCheckMs;
  private static Pressure lastPressure = Pressure.HEALTHY;
  private static long lastFree;

  /**
   * Free memory now, at most every 5 s (a binder call): TIGHT = under twice Android's line (or
   * Android says low), ROOM = on screen with enough free for [growBy] more and the box's
   * reserve, else HEALTHY.
   */
  static synchronized Pressure check(long growBy) {
    long now = SystemClock.elapsedRealtime();
    ActivityManager am = activityManager;
    if (am == null) return Pressure.HEALTHY;
    if (now - lastCheckMs < 5_000) return lastPressure;
    lastCheckMs = now;
    ActivityManager.MemoryInfo mi = new ActivityManager.MemoryInfo();
    am.getMemoryInfo(mi);
    lastFree = mi.availMem;
    long keep = Math.max(3 * mi.threshold, mi.totalMem / 5);
    if (mi.lowMemory || mi.availMem < 2 * mi.threshold) {
      lastPressure = Pressure.TIGHT;
    } else if (visible && mi.availMem - growBy > keep) {
      lastPressure = Pressure.ROOM;
    } else {
      lastPressure = Pressure.HEALTHY;
    }
    return lastPressure;
  }

  /** The free memory the last {@link #check} read, in MB (Send log). */
  static long lastFreeMb() {
    return lastFree / MB;
  }

  static synchronized void register(@NonNull ReadAhead ring) {
    rings.add(ring);
  }

  static synchronized void unregister(@NonNull ReadAhead ring) {
    rings.remove(ring);
  }

  @VisibleForTesting
  static void trim(int level) {
    if (level >= ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN) {
      // VesperTV left the screen: the app in front (YouTube under a PiP window, a game) needs
      // the memory; a paused movie doesn't need it either. Grows back once on screen.
      visible = false;
      shrinkAll(BASE_BYTES, String.format(Locale.US, "VesperTV left the screen (level %d)",
          level));
    } else if (level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL) {
      shrinkAll(BASE_BYTES, "Android: memory critical");
    } else if (level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW) {
      shrinkAll(-4, "Android: memory low");
    } else if (level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_MODERATE) {
      shrinkAll(-2, "Android: memory getting low");
    }
  }

  /** [to] bytes, or a negative divisor of each ring's size now (-2 = half). */
  private static void shrinkAll(long to, @NonNull String why) {
    List<ReadAhead> now;
    synchronized (ReadAheadMemory.class) {
      now = new ArrayList<>(rings);
    }
    for (ReadAhead ring : now) {
      long bytes = to >= 0 ? to : ring.limitBytes() / -to;
      ring.shrinkTo(bytes, why);
    }
    if (!now.isEmpty()) Log.i(TAG, "trim: " + why);
  }
}
