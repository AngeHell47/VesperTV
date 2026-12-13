// Copyright 2013 The Flutter Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.
// Changed by VesperTV contributors (2026): those changes are under the GNU GPL v3
// (see LICENSE-VESPERTV.md); Flutter's original code here stays under the BSD LICENSE.

package io.flutter.plugins.videoplayer.texture;

import android.content.Context;
import android.view.Surface;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.RestrictTo;
import androidx.annotation.VisibleForTesting;
import androidx.media3.common.MediaItem;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.exoplayer.DefaultLoadControl;
import androidx.media3.exoplayer.DefaultRenderersFactory;
import androidx.media3.exoplayer.ExoPlayer;
import androidx.media3.exoplayer.audio.AudioSink;
import androidx.media3.exoplayer.audio.DefaultAudioSink;
import io.flutter.plugins.videoplayer.DtsSoftwareDecoders;
import io.flutter.plugins.videoplayer.ExoPlayerEventListener;
import io.flutter.plugins.videoplayer.FloatingPlayer;
import io.flutter.plugins.videoplayer.VideoAsset;
import io.flutter.plugins.videoplayer.VideoPlayer;
import io.flutter.plugins.videoplayer.VideoPlayerCallbacks;
import io.flutter.plugins.videoplayer.VideoPlayerOptions;
import io.flutter.view.TextureRegistry.SurfaceProducer;

/**
 * A subclass of {@link VideoPlayer} that adds functionality related to texture view as a way of
 * displaying the video in the app.
 *
 * <p>It manages the lifecycle of the texture and ensures that the video is properly displayed on
 * the texture.
 */
public final class TextureVideoPlayer extends VideoPlayer implements SurfaceProducer.Callback {
  // True when the ExoPlayer instance has a null surface.
  private boolean needsSurface = true;
  // VesperTV patch: output goes to a MultiviewTiles SurfaceView, not the texture.
  private boolean tile = false;

  /**
   * Creates a texture video player.
   *
   * @param context application context.
   * @param events event callbacks.
   * @param surfaceProducer produces a texture to render to.
   * @param asset asset to play.
   * @param options options for playback.
   * @return a video player instance.
   */
  // TODO: Migrate to stable API, see https://github.com/flutter/flutter/issues/147039.
  @UnstableApi
  @NonNull
  public static TextureVideoPlayer create(
      @NonNull Context context,
      @NonNull VideoPlayerCallbacks events,
      @NonNull SurfaceProducer surfaceProducer,
      @NonNull VideoAsset asset,
      @NonNull VideoPlayerOptions options) {
    final boolean passthrough = options.allowEncodedAudio
        && io.flutter.plugins.videoplayer.AudioPassthrough.isEnabled();
    options.effectivePassthrough = passthrough;
    // VesperTV patch: Multiview's frame saver (ThinningVideoRenderer), switched from Dart.
    io.flutter.plugins.videoplayer.FrameThinning thinning =
        new io.flutter.plugins.videoplayer.FrameThinning();
    TextureVideoPlayer player = new TextureVideoPlayer(
        events,
        surfaceProducer,
        asset.getMediaItem(),
        options,
        () -> {
          ExoPlayer.Builder builder = new ExoPlayer.Builder(context);
          DefaultLoadControl.Builder loadControlBuilder = new DefaultLoadControl.Builder();
          // Multiview's buffer policy. Texture players are Multiview plus
          // the main player in Compatibility video (Android 7 and older,
          // or the Settings switch); these sizes suit one stream too.
          // Xtream live is progressive .ts: it arrives at real-time speed,
          // so the cushion never grows beyond what's held before playback
          // (re)starts. The old 500 ms start thresholds meant any network
          // hiccup over ~0.5 s rebuffered, then resumed after another
          // 0.5 s — repeated micro-stutter. ~2.5 s to start / 4 s after a
          // rebuffer is in line with what other IPTV players hold. The old
          // 90-120 s min/max did nothing for progressive live (it can never
          // fill ahead of real time) — back to modest values.
          // 2026-11-03: measured on Blcktv, FHD channels routinely pause 3-6.6 s
          // between bursts, so a 2.5 s cushion ran dry on most of them. After a
          // stall, rebuild 8 s so the next gap doesn't show.
          // 2026-11-17: the 4 s held before starting made every Multiview screen
          // ~4 s slower than a channel change, and screens start one after the
          // other (AMD: "clunky"). 1 s to start, then Live buffer > Gradual
          // grows the cushion while playing, like the main player
          // (VideoPlayer.setLiveBuffer, Dart VodBuffering.configureTile).
          loadControlBuilder.setBufferDurationsMs(
              /* minBufferMs= */ 15_000,
              /* maxBufferMs= */ 30_000,
              /* bufferForPlaybackMs= */ 1_000,
              /* bufferForPlaybackAfterRebufferMs= */ 8_000);
          // Small-RAM devices: a byte cap per screen (see BufferBudget).
          io.flutter.plugins.videoplayer.BufferBudget.apply(
              context, loadControlBuilder,
              io.flutter.plugins.videoplayer.BufferBudget.TEXTURE_PLAYER_BYTES);
          if (options.backBufferDurationMs != null) {
            if (options.backBufferDurationMs < 0) {
              throw new IllegalArgumentException("backBufferDurationMs must be at least 0");
            }
            if (options.backBufferDurationMs > 0) {
              // Clamp the value to ensure it fits within the int range expected by
              // DefaultLoadControl.
              int backBufferInt =
                  (int) Math.min(options.backBufferDurationMs.longValue(), Integer.MAX_VALUE);
              loadControlBuilder.setBackBuffer(backBufferInt, /* retainBackBufferFromKeyframe= */ true);
            }
          }
          builder.setLoadControl(loadControlBuilder.build());
          // Stock selection, except DTS decoded by FFmpeg keeps the box decoder's rank
          // (DtsSoftwareDecoders).
          androidx.media3.exoplayer.trackselection.DefaultTrackSelector trackSelector =
              new DtsSoftwareDecoders.TrackSelector(context);
          // Same audio setup as PlatformViewVideoPlayer.create() — see that
          // class's own doc comment for the full HDMI-passthrough/
          // setVolume() story. This class didn't need it when every
          // texture-view instance was a single always-visible stream, but
          // Multiview switched to texture views (see multiview_screen.dart's
          // own doc comment on the CPU cost of platform views) without
          // carrying this fix along — left every Multiview cell on the
          // stock, Context-aware AudioSink and no FFmpeg-decoder
          // preference, silently reintroducing both bugs this was written
          // to avoid.
          DefaultRenderersFactory renderersFactory =
              new DefaultRenderersFactory(context) {
                @Override
                protected void buildVideoRenderers(
                    Context rendererContext, int extensionMode,
                    androidx.media3.exoplayer.mediacodec.MediaCodecSelector selector,
                    boolean fallback, android.os.Handler handler,
                    androidx.media3.exoplayer.video.VideoRendererEventListener listener,
                    long joiningMs, java.util.ArrayList<androidx.media3.exoplayer.Renderer> out) {
                  // The stock MediaCodec video renderer becomes the thinning one; extension
                  // renderers stay as they are.
                  java.util.ArrayList<androidx.media3.exoplayer.Renderer> stock =
                      new java.util.ArrayList<>();
                  super.buildVideoRenderers(rendererContext, extensionMode, selector, fallback,
                      handler, listener, joiningMs, stock);
                  for (androidx.media3.exoplayer.Renderer r : stock) {
                    if (r.getClass()
                        == androidx.media3.exoplayer.video.MediaCodecVideoRenderer.class) {
                      out.add(io.flutter.plugins.videoplayer.ThinningVideoRenderer.create(
                          rendererContext, getCodecAdapterFactory(), selector, fallback,
                          handler, listener, joiningMs, thinning));
                    } else {
                      out.add(r);
                    }
                  }
                }

                // Subtitle sync (the Compatibility video main player): see
                // PlatformViewVideoPlayer.
                @Override
                protected void buildTextRenderers(
                    Context rendererContext,
                    androidx.media3.exoplayer.text.TextOutput output,
                    android.os.Looper outputLooper, int extensionMode,
                    java.util.ArrayList<androidx.media3.exoplayer.Renderer> out) {
                  out.add(io.flutter.plugins.videoplayer.SubtitleDelay.create(
                      output, outputLooper));
                }

                @Nullable
                @Override
                protected AudioSink buildAudioSink(
                    Context context,
                    boolean enableFloatOutput,
                    boolean enableAudioOutputPlaybackParams) {
                  // Multiview must keep per-instance volume; only the main
                  // Compatibility player explicitly permits encoded output.
                  @SuppressWarnings("deprecation")
                  DefaultAudioSink.Builder sink = passthrough
                      ? new DefaultAudioSink.Builder(context)
                      : new DefaultAudioSink.Builder();
                  return io.flutter.plugins.videoplayer.AudioDelay.wrap(sink
                      .setEnableFloatOutput(enableFloatOutput)
                      .setEnableAudioOutputPlaybackParameters(enableAudioOutputPlaybackParams)
                      .build());
                }
              };
          // ON, not PREFER — see PlatformViewVideoPlayer.create()'s own doc
          // comment for the full story (real Multiview instability traced
          // to PREFER needlessly software-decoding plain AAC instead of
          // using the hardware decoder).
          renderersFactory.setExtensionRendererMode(
              DefaultRenderersFactory.EXTENSION_RENDERER_MODE_ON);
          // DTS to FFmpeg — see PlatformViewVideoPlayer.
          renderersFactory.setMediaCodecSelector(DtsSoftwareDecoders.INSTANCE);
          // Next decoder on a failed start — see PlatformViewVideoPlayer.
          renderersFactory.setEnableDecoderFallback(true);
          // A frozen live tile (playing, clock not advancing) is failed after 4 s instead of
          // media3's default 10 s, so ExoPlayerEventListener's in-place recovery kicks in sooner.
          builder.setStuckPlayingDetectionTimeoutMs(4_000);
          builder
              .setTrackSelector(trackSelector)
              .setMediaSourceFactory(asset.getMediaSourceFactory(context))
              .setRenderersFactory(renderersFactory);
          return builder.build();
        });
    player.frameThinning = thinning;
    return player;
  }

  // TODO: Migrate to stable API, see https://github.com/flutter/flutter/issues/147039.
  @UnstableApi
  @VisibleForTesting
  public TextureVideoPlayer(
      @NonNull VideoPlayerCallbacks events,
      @NonNull SurfaceProducer surfaceProducer,
      @NonNull MediaItem mediaItem,
      @NonNull VideoPlayerOptions options,
      @NonNull ExoPlayerProvider exoPlayerProvider) {
    super(events, mediaItem, options, surfaceProducer, exoPlayerProvider);

    surfaceProducer.setCallback(this);

    // VesperTV patch: a native Multiview tile (MultiviewTiles) already drew into its own
    // SurfaceView, bound by VideoPlayer before prepare; the texture is never used.
    tile = options.nativeSurfaceHolder != null;
    if (tile) {
      // Created but unused: the producer's release() calls Surface.release() on it and threw
      // a NullPointerException when it was never asked for (+585, LOG-YFGHLM).
      surfaceProducer.getSurface();
      needsSurface = false;
      return;
    }
    Surface surface = surfaceProducer.getSurface();
    this.exoPlayer.setVideoSurface(surface);
    needsSurface = surface == null;
  }

  @NonNull
  @Override
  protected ExoPlayerEventListener createExoPlayerEventListener(
      @NonNull ExoPlayer exoPlayer, @Nullable SurfaceProducer surfaceProducer) {
    if (surfaceProducer == null) {
      throw new IllegalArgumentException(
          "surfaceProducer cannot be null to create an ExoPlayerEventListener for"
              + " TextureVideoPlayer.");
    }
    boolean surfaceProducerHandlesCropAndRotation = surfaceProducer.handlesCropAndRotation();
    return new TextureExoPlayerEventListener(
        exoPlayer, videoPlayerEvents, surfaceProducerHandlesCropAndRotation);
  }

  @RestrictTo(RestrictTo.Scope.LIBRARY)
  public void onSurfaceAvailable() {
    // VesperTV patch: the picture is in the PiP window (FloatingPlayer): it comes back with
    // restoreOwnOutput.
    if (FloatingPlayer.isFloating(exoPlayer)) return;
    if (needsSurface && !tile) {
      // TextureVideoPlayer must always set a surfaceProducer.
      assert surfaceProducer != null;
      exoPlayer.setVideoSurface(surfaceProducer.getSurface());
      needsSurface = false;
    }
  }

  @RestrictTo(RestrictTo.Scope.LIBRARY)
  public void onSurfaceCleanup() {
    if (tile) return;
    // VesperTV patch: the texture goes (VesperTV in the background), the PiP window keeps
    // drawing; the texture is bound again when the picture comes back.
    if (FloatingPlayer.isFloating(exoPlayer)) {
      needsSurface = true;
      return;
    }
    exoPlayer.setVideoSurface(null);
    needsSurface = true;
  }

  @Override
  protected void restoreOwnOutput() {
    if (tile) return;
    assert surfaceProducer != null;
    exoPlayer.setVideoSurface(surfaceProducer.getSurface());
    needsSurface = false;
  }

  public void dispose() {
    // Super must be called first to ensure the player is released before the surface.
    super.dispose();

    // TextureVideoPlayer must always set a surfaceProducer.
    assert surfaceProducer != null;
    surfaceProducer.release();
  }
}
