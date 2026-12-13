// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// VesperTV's own file: GNU GPL v3 with the App Store exception, not BSD (see
// LICENSE-VESPERTV.md in the video_player_android folder).
// VesperTV patch: where the read-ahead ring's bytes live (ReadAhead).
package io.flutter.plugins.videoplayer;

import android.os.Build;
import android.os.SharedMemory;
import android.util.Log;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.RequiresApi;
import java.nio.ByteBuffer;

/**
 * The ring's blocks, made as they are first written, freed one by one when the ring shrinks.
 * Every call is made under ReadAhead's lock: a block is never freed while it's read or written.
 *
 * <p>Native ({@code SharedMemory}, Android 8.1+): outside the Java heap, its pages taken as they
 * are written, given back at once when freed. Android's {@code ByteBuffer.allocateDirect} lives
 * in the Java heap, which also holds the player's own 256 MB buffer; it stays for older Android,
 * tests, and a block the system refuses natively.
 */
final class ReadAheadStore {
  private static final String TAG = "VesperReadAhead";

  private final int blockBytes;
  private final boolean nativeMemory;
  @Nullable private ByteBuffer[] blocks;
  @Nullable private Object[] shared;
  private long bytes;
  private boolean nativeRefused;

  ReadAheadStore(int blockCount, int blockBytes, boolean nativeMemory) {
    this.blockBytes = blockBytes;
    this.nativeMemory = nativeMemory && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1;
    blocks = new ByteBuffer[blockCount];
    shared = new Object[blockCount];
  }

  int blockCount() {
    ByteBuffer[] b = blocks;
    return b == null ? 0 : b.length;
  }

  /** Bytes held now. */
  long bytes() {
    return bytes;
  }

  boolean isNative() {
    return nativeMemory && !nativeRefused;
  }

  @Nullable
  ByteBuffer get(int i) {
    ByteBuffer[] b = blocks;
    return b == null ? null : b[i];
  }

  /** Block [i], made now if it isn't; null once released. */
  @Nullable
  ByteBuffer getOrCreate(int i) {
    ByteBuffer[] b = blocks;
    if (b == null) return null;
    if (b[i] != null) return b[i];
    ByteBuffer made = null;
    if (nativeMemory && !nativeRefused) made = makeNative(i);
    if (made == null) made = ByteBuffer.allocateDirect(blockBytes);
    b[i] = made;
    bytes += blockBytes;
    return made;
  }

  @Nullable
  private ByteBuffer makeNative(int i) {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O_MR1) return null;
    try {
      return makeShared(i);
    } catch (Throwable e) {
      // Out of file descriptors or memory: the rest of this ring goes to the Java heap.
      nativeRefused = true;
      Log.w(TAG, "native memory refused, Java heap for the rest", e);
      return null;
    }
  }

  @RequiresApi(Build.VERSION_CODES.O_MR1)
  private ByteBuffer makeShared(int i) throws Exception {
    SharedMemory memory = SharedMemory.create("vesper-readahead", blockBytes);
    try {
      ByteBuffer buffer = memory.mapReadWrite();
      Object[] s = shared;
      if (s != null) s[i] = memory;
      return buffer;
    } catch (Exception e) {
      memory.close();
      throw e;
    }
  }

  /** Block [i] goes (its memory back to the box). */
  void free(int i) {
    ByteBuffer[] b = blocks;
    if (b == null || b[i] == null) return;
    ByteBuffer buffer = b[i];
    b[i] = null;
    bytes -= blockBytes;
    Object[] s = shared;
    Object memory = s == null ? null : s[i];
    if (s != null) s[i] = null;
    if (memory != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
      closeShared(memory, buffer);
    }
  }

  @RequiresApi(Build.VERSION_CODES.O_MR1)
  private static void closeShared(@NonNull Object memory, @NonNull ByteBuffer buffer) {
    try {
      SharedMemory.unmap(buffer);
    } catch (Throwable ignored) {
      // Already unmapped.
    }
    ((SharedMemory) memory).close();
  }

  /** Everything goes (the player stopped). */
  void release() {
    ByteBuffer[] b = blocks;
    if (b == null) return;
    for (int i = 0; i < b.length; i++) free(i);
    blocks = null;
    shared = null;
  }
}
