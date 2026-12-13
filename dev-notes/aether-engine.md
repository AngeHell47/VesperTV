# AetherEngine: the second player on Apple (iOS / tvOS 18+)

Owner, 2026-12-02, after seeing Lume's engine list: "a more proficient player for
newer OS and keep the ability to run on older OS (our mpv player) having the app
switch automatically and even let the users try to force one or the other". Then
"build the whole code just don't build an IPA for now".

[AetherEngine](https://github.com/superuser404notfound/AetherEngine) (LGPL-3.0 with
an App Store exception, by Vincent Herbst): FFmpeg opens the stream, VideoToolbox
decodes, Apple's own AVPlayer presents. Unlike mpv on Apple it keeps Apple's HDR
path: Dolby Vision / HDR10 / HLG switch the TV's mode (Match Content), and E-AC-3
Atmos passes through to a receiver. Its own benchmark (M1 Mac, 4K HDR MKV) puts
mpv at more than 20 times its GPU power. Used by about 25 apps, Lume and Silo's
Apple client among them. Pinned to **7.78.0** (`engine/Package.swift`, exact).

## What plays with what

| Device | Full screen | Preview, mini player, Multiview, trailers |
| --- | --- | --- |
| Apple TV / iPhone / iPad on tvOS / iOS 18+, engine in the build | AetherEngine (Settings > Playback > Video player) | mpv |
| Older systems, simulator, a build without the engine | mpv | mpv |
| Android, computers | unchanged | unchanged |

Settings > Playback > **Video player** (only where the engine can run; device-only
key `vesper_player_engine`, kept by a backup, never transferred):

- **Automatic** (default): AetherEngine only for DV / HDR (since 2026-12-12, see
  "Automatic = DV / HDR only" below); a stream that fails to open there (before
  its first picture, not a provider refusal) plays with mpv in the same screen
  at the same place, and that link stays on mpv for the rest of the run
  (`PlayerEngine.noteFailed`).
- **AetherEngine**: every full screen, no switch to mpv (for testing what fails;
  Atmos with height on SDR films).
- **mpv**: as before.

### Automatic = DV / HDR only (2026-12-12, `claude/aether-when-hdr`)
Owner (his wife's iPhone): "From the preview to full screen it does feel like it's
reconnecting. Screen goes black for a split second"; Binary01 (Discord, iPhone, a
slower provider) got the black "for a while", and a 1-connection account can't
overlap two. Owner: "had Aether kicks in when DV or HDR is needed. Because 4k ESPN are
HDR for example with TNT and skysports too." Decision table `PlayerEngine.decideWith`
(`EngineStart` keepPreview / mpv / aether + `watch`), facts in
`lib/services/aether/hdr_streams.dart`:
- **From the preview**: the preview's mpv player and stream go full screen as they
  are, unless the stream is already known DV / HDR (then the old let-go + reopen).
- **Opened directly** (OK twice, a movie, Continue Watching): known DV / HDR =
  AetherEngine at once; else mpv.
- **Known** (`knownRangeOf`): `HdrChannels` (device-only `vesper_hdr_channels`, 500
  max; earned by an HDR decode on mpv or AetherEngine's `sourceFormat`, lost by an
  SDR one; the preview teaches it too: `DesktopLiveRecovery._measure` at 5 s / 20 s),
  then Media Hub's stream tags (`archiveStreamFormats`: Dolby Vision, HDR10(+), HDR,
  HLG), then the channel's name (HDR / HDR10 / HLG / Dolby Vision; a bare "DV" is not
  trusted in a channel name).
- **Watch** (`_checkHdr`, mpv full screen, once per open): `MpvVideoFacts` =
  `video-params/gamma` pq / hlg, `primaries` bt.2020, `colormatrix` dolbyvision,
  `current-tracks/video/dolby-vision-profile`; DV / HDR = remembered + one switch
  (`_useAether`: mpv lets go, up to 3 s, AetherEngine opens at the same place). Not in
  catch-up, trailers or PiP.
- **Zaps / next episode** (`_openMedia`): AetherEngine player + a target not known HDR =
  mpv (`_useMpv`); mpv + known HDR = AetherEngine (`_useAether`).
- **Cover** while AetherEngine opens after mpv (`EngineSwitchCover`): the channel's
  logo + a spinner over the black until its first frame. Not the preview's last frame:
  on Apple TV it is on mpv's native plane (no Flutter texture), and mpv's screenshot of
  an HDR frame is not tone-mapped while it would hold the one connection longer.
- Send log: `PlayerEngine: <ch>: full screen stays on the preview's mpv (keepPreview
  (watching for HDR): not known HDR)`, `full screen stays on mpv (SDR h264 1080p)`,
  `full screen -> AetherEngine (HDR10 pq bt2020)` / `(remembered HDR)` / `(tags say
  Dolby Vision)`.
- **Atmos / TrueHD** (owner, same day: "Yes they should start with Aether"): known before
  opening only (`knownForAether`): `AtmosTitles` (device-only `vesper_atmos_titles`, learned
  from AetherEngine's `atmosTracks` and mpv's `audio-codec-name` truehd, never unlearned:
  mpv can't see E-AC-3 JOC), Media Hub stream name / title / file name (`atmosWordIn`:
  Atmos, DDPA5.1, TrueHD / True-HD), a channel name. No switch after mpv decodes the sound
  (a second open just for audio). mpv makes plain channels of Atmos (tvOS has no
  passthrough), so untagged Atmos needs the AetherEngine choice.
- **mpv could not open it** (LOG-WZJQCV, iPhone iOS 27.2.1, playlist "Trex"): mpv "Failed to
  open" + the provider answering that link 200 (`StreamOpenCheck`) =
  `PlayerEngine.noteMpvFailed`: that link's full screen goes to AetherEngine for the run
  (a dead preview isn't kept; an mpv full screen on it switches through `mpvFailures`).
  That log's cause: mpv's own TLS (`tls: mbedtls_ssl_handshake returned -0x4e` after
  `tcp: ffurl_read returned 0xffffffc4` = ETIMEDOUT) on the https link, while Dart's request
  and AetherEngine (Apple's TLS) got 200. media_kit_libs_ios_video 1.1.4 = libmpv-darwin-build
  v0.6.0 = ffmpeg 6.0 + **mbedTLS 3.4.1**, whose default build has no TLS 1.3 (on by default
  from 3.6): a server that only speaks TLS 1.3 (or ciphers mbedTLS 3.4 lacks) can't be opened
  by mpv on iPhone / iPad / Apple TV / Mac. Not confirmed against that host (no Trex playlist
  on the PC); confirmed on the PC's Windows libmpv (also mbedTLS): a local TLS 1.3-only server
  = "tls: A fatal alert ..." + "Failed to open", TLS 1.2 opens in 0.04 s. **Fixed by
  `MpvTlsFallback`** (lib/services/mpv_tls_fallback.dart): mpv's TLS failing on a link the app's
  own request gets answered (an ffmpeg `tls:` error line, or "Failed to open" on an https link
  + StreamOpenCheck < 400) notes the server's host (device-only `vesper_mpv_tls_hosts`, 50);
  from then on its mpv streams (previews, full screen, Multiview tiles, every place through
  `openDesktopStream`) open through `PlaylistDnsRelay` (`urlFor(mpv: true)`), where Dart does
  the TLS with the playlist's DNS or the system's. Live channels reconnect into it by
  themselves (DesktopLiveRecovery); a movie that never showed a picture reopens
  (`MpvTlsFallback.added`). `mpvFailureStep`: the relay first, and only a failure through
  the relay goes to AetherEngine (the reverse rule). iPhone / iPad / Apple TV / Mac /
  Windows; not Linux (system libmpv) or Android. Send log `MpvTls:` + the relay's line
  "TLS by the app". StreamOpenCheck now also logs the playlist's first part ("segment, http,
  another host: HTTP 458 ..."), for the DNS-relay case ("hls: Error when loading first
  segment").
- **Live cushion** (LOG-CSS4JW, Binary01, iPhone, a slow bursty provider, every channel
  stalled ~8 s in: "#524 the client is running thin: 1.92s / 1.43s of fetched runway",
  `edgeCushion=off`): the bridge sets `LoadOptions.liveEdgeCushionSeconds`
  (`PlayerEngine.liveCushionSeconds`: Live buffer, at least 4 s, Gradual 8 s, max 45). It
  costs that much delay behind live (a raw TS channel fills it at 1x after its burst). Swift:
  compiled on the iOS / tvOS CI only.
- Tests: test/player_engine_hdr_test.dart (decision table, memory, tags, names).
- **The switch's cover** (owner, TestFlight 1278, ESPN 4K: "Double spinner and the picture
  didn't freeze it shows the logo"; `claude/aether-switch-cover`): until AetherEngine's first
  picture, `EngineSwitchCover` shows mpv's last picture frozen with one spinner in the middle
  (the player's buffering spinner, `DesktopBufferingSpinner`, waits while the cover is up).
  - Apple TV, mpv on the plane: `AppleTvVideoPlane.holdLastPicture` keeps the plane full
    screen and visible while mpv closes (`playerClosing` keeps its holes clear and doesn't
    hide it; the hole callback leaves it alone), so the Metal layer's last presented frame
    stays on screen, HDR included, no screenshot. AetherEngine's container goes to the back of
    the window when it shows (VesperAetherPlugin `ensureContainer`), so the held plane sits in
    front of it; `endHold` hides the plane at AetherEngine's first frame, the screen closing,
    `_useMpv`, another player attaching, or 20 s. The cover then draws only the spinner.
    Relies on the layer keeping its contents after mpv's Vulkan output (MoltenVK swapchain) is
    destroyed (`vid=no`, then dispose): **not seen on a device yet**. If it doesn't, the owner
    sees black + spinner for that moment: Send log `VideoPlane: last picture kept full screen`
    then `VideoPlane: last picture let go (AetherEngine's first picture)`.
  - Texture (iPhone, an Apple TV player off the plane): media_kit unregisters the texture on
    dispose, so the last frame doesn't simply stay. `PlaneVideoState.captureTexture` takes the
    texture's place (`RepaintBoundary.toImage`, at most 1280 wide, before mpv goes, 800 ms
    cap); a capture that comes out one colour (`pictureLooksBlank`: Impeller not reaching the
    external texture) = the logo. Log `EngineSwitch: last picture kept (WxH, texture)` /
    `EngineSwitch: no picture to keep, the channel logo`. Not seen on an iPhone yet.
  - Nothing kept (or a zap inside AetherEngine): the channel's logo above the spinner.
  - Back from an AetherEngine full screen: the guide's preview reopens the channel ~0-2 s
    later, so the TV home found nothing playing and focused the tabs / groups (LOG-CSS4JW,
    "restore: nothing playing, tabs column"; owner 1278 photo). `_handleBack` now calls
    `DesktopMiniPlayer.returningFromFullScreen(channel)`: `takeJustMinimized` is true and
    `returningChannel` counts as playing for the guide's restore and group choice (6 s, until
    `play` / `clear`); `playReturning` reopens it unless another channel started meanwhile.
  - Tests: engine_switch_cover_test (7), guide_back_from_aether_test (3; the "nothing coming
    back" case logs LOG-CSS4JW's line).

### Before 2026-12-12
Every full screen AetherEngine can play uses it (owner, 2026-12-03, after 1160
played every live channel on mpv: "aether should be used in every fullscreen when
selected"). A live channel taken over from the guide's or Home's preview: the
preview's mpv player lets its stream go (`DesktopLiveRecovery.disposePlayerAndWait`,
one connection, up to 3 s) and the full screen opens the channel with AetherEngine
(log `PlayerEngine: <channel>: the preview (mpv) lets go, full screen opens it with
AetherEngine`), so going full screen costs a reopen (~1-2 s) and the preview's
buffer. A catch-up taken from the preview stays on mpv. Back from an AetherEngine
live channel reopens it in the guide's preview with mpv once the engine let go of
the stream, a catch-up or a movie just ends.

## Pieces

- `third_party/vesper_aether/engine/` (Swift package, product `VesperAetherEngine`,
  dynamic, iOS / tvOS 18): `VesperAetherBridge.swift`, an `@objc` class
  (`VesperAetherBridge`) that takes and gives dictionaries, one `AetherEngine` +
  `AetherPlayerView` per player id. Swift 5 language mode, everything
  `@MainActor`. Written against the documented API (docs/api.md of 7.78); values
  whose exact type the docs leave open go out as `Any` and optionals through
  `opt(_:)`, so a field being optional or not doesn't break the build.
- `third_party/vesper_aether/{ios,tvos}/Classes/VesperAetherPlugin.swift` (one file,
  `test/aether_plugin_sources_test.dart` keeps the copies equal and the selectors
  matching the bridge's): loads the framework, forwards the `vesper/aether`
  channel, and shows each player's view behind the transparent Flutter view
  (`AetherPlane`, like the Apple TV mpv plane `VesperVideoPlane`; each keeps the
  Flutter view see-through while the other's picture shows).
- Dart: `lib/services/aether/aether_player.dart` (`AetherPlayer`, a media_kit
  `PlatformPlayer`: `Player(platformPlayer: AetherPlayer())` takes the same calls
  and gives the same `state` / `stream` as mpv, so `DesktopPlayerScreen` keeps its
  code), `player_engine.dart` (`PlayerEngine`: availability, the choice, the
  Automatic switch; `isAetherPlayer`, `aetherOf`, `mpvOf`), `aether_timeshift.dart`,
  `lib/widgets/aether_video.dart` (the hole + where it is).

### Embedded, never linked

The app's minimum stays iOS 15 / tvOS 15. A framework the app links is loaded at
launch, and the engine's iOS 18 symbols would stop the app on an older system. So:

1. CI builds the engine (`tools/apple/build_aether_engine.sh <ios|tvos> <dir>`,
   device slice only; an installed Xcode 27 is used for it when the runner has one)
   into `third_party/vesper_aether/<platform>/Frameworks/*.xcframework`
   (`VesperAetherEngine` with AetherEngine's resource bundle inside, plus FFmpeg's
   `AetherLib*` frameworks). Not committed; cached by the engine's sources.
2. The podspec vendors them; CocoaPods copies and signs them into the app.
3. The Podfiles' `post_integrate` removes their `-framework` flags from every
   xcconfig CocoaPods wrote: copied, not linked.
4. `VesperAetherPlugin` loads `Frameworks/VesperAetherEngine.framework` with
   `Bundle.load` only after `#available(iOS 18, tvOS 18)`, finds
   `VesperAetherBridge` with `NSClassFromString` and calls it through the
   `VesperAetherCalls` @objc protocol (`unsafeBitCast`).

Two FFmpegs in one app: mpv's is inside `Mpv.framework`, which exports only
`mpv_*`; the engine's are its own dynamic `AetherLib*` frameworks (two-level
namespace). AetherEngine's installation.md says that setup needs nothing more.

App Store: an embedded framework whose minimum is ABOVE the app's is reported to
pass Apple's check (ITMS-90208 is about one below it). Not tried yet: run one
validation before the first TestFlight with the engine.

A failed engine build step (`continue-on-error`) leaves the app on mpv with a
warning; Settings then has no Video player row.

## Channel `vesper/aether`

Dart -> native: `available`, `create {id}`, `open {id, url, headers, start, live,
dvr, autoplay, audioLanguages, audioDelay}` (answers after the load: `{ok}` or
`{ok: false, kind, message, domain, code}` or `{cancelled}`), `play`, `pause`,
`seek {seconds}`, `liveEdge`, `rate`, `volume {0..1}`, `audioDelay {seconds}`,
`audioTrack {index}`, `subtitleTrack {index | -1}`, `stop`, `dispose`,
`frame {id, x, y, w, h}` (window points), `hide`.

Native -> Dart: `event {id, type, ...}`: `state` (engine state + playback phase),
`time` (4 Hz: pos, dur, buf, live, edge, lo, hi, behind), `tracks`, `video` (size,
pixel aspect, format, sourceFormat, dvProfile, codec, fps, bitrate, decoders,
route, audioDelivery, container), `firstFrame`, `sub {lines}` (10 Hz: the cues at
the picture's time, picture subtitles read as text with
`recognizesBitmapSubtitleText`), `error` (a session that died after its load),
`ended`, `log`. And `log [lines]`: the engine's own log, once a second, at most 60
lines, links removed on the Dart side (`AetherChannel.withoutLinks`).

## How the app's features map

- **Picture modes**: the bridge sets `videoGravity = .resize`; `AetherVideo` sizes
  the hole with `VideoFit.sizeIn` (the engine's source size x pixel aspect) and the
  view fills it; the screen edge crops. Its `OverflowBox` is loose both ways (a
  tight parent's minimum stretched a fitted box back to the whole pane).
- **Subtitles**: the app's `SubtitleView` from the engine's lines (Subtitle style
  applies). `maximumSubtitleAdvanceSeconds = 0` (no second read of a remote MKV).
- **Audio / subtitle tracks**: media_kit tracks with the engine's ids; a pick
  costs the engine a session-preserving reload (its rule).
- **Audio delay**: in the open (`audioDelaySeconds`), a change through
  `setAudioDelay` (`DesktopAudio`).
- **Live pause & rewind**: `dvrWindowSeconds` = Settings' minutes at the open;
  `DesktopTimeshift` runs unchanged on `AetherTimeshiftMpv`, which answers its
  `demuxer-cache-state` reads from the engine's `seekableLiveRange` / live edge.
  No copy file: its size limit never applies (the engine keeps at most a quarter
  of the free space, 2 GB).
- **Reconnects**: the engine's own; `liveSourceReset` -> back off, ask it to renew
  the source (`retryLiveSourceRecovery`); refused or 4 in a minute -> `ended`, and
  `DesktopLiveRecovery` (waits, backup servers, copies) reopens. mpv's freeze
  guard is skipped (`nativeVideoFrameRecovery` on live).
- **Badges / Data pool / overlay**: from the `video` event (HDR10 / Dolby Vision /
  HLG badge, Atmos for an Atmos track; the Data pool rows under mpv's names,
  `DesktopStreamStats.aetherValues`). No network counters: the overlay's download
  lines stay empty. **Rebuffers** (GitHub #32): `AetherPlayer.rebuffers`, mpv's
  `RebufferCount` rules fed from the engine's phases (`_feedRebuffers`, changes
  only: phase `playing` = not idle, `rebuffering` / `stalled(...)` = cache wait,
  `seeking`, not playing = paused); `_openAether` calls `beginRebuffers(channel.id)`
  (another channel = 0, a reopen carries on) and attaches it to the media_kit
  Player (`RebufferCount.attach`), where the overlay's AetherPlayer branch and the
  card read it. Assumes the engine reports a stall as `rebuffering` /
  `stalled(...)` after `playing`: check the Send log's phases on a real stall.
- **tvOS display**: the engine writes the HDR / frame-rate criteria itself
  (`displayCriteriaOwner .engine`), `matchContentEnabled` = the Apple TV's own Match
  Content switch. The app's `AppleTvDisplayMatch` only acts on mpv players.
- **Background**: tvOS drops a video session in the background, iOS a paused one
  after its grace window; back on screen the bridge reloads at the place
  (`needsForegroundVideoRestore`), live channels reopen through
  `AppleTvComeback` as before.
- **PiP (iPhone)**: as with mpv: the engine stops, `IosPip` floats the link.
- **Radio screen (2026-12-03):** `DesktopRadioLayer` sits over `AetherVideo` too
  and reads the engine: `RadioDetect.aetherAudioOnly` = no first frame, no video codec
  or height in the `video` facts, an audio track (3 readings, `RadioWatch`).
- **Quality tags (2026-12-03):** a live channel's size / fps / codec from the `video`
  facts go to `PlaylistManager.recordMeasured` (`_noteAetherMeasure`,
  `AetherVideoInfo.codecLabel`): the Stream sources drawer's tags.
- **Atmos with heights (owner, 2026-12-03: option 1 "and we can test a next build if it
  passes Testflight review"):** Krampus' TrueHD Atmos reached his receiver as E-AC-3 5.1
  (`AudioBridge mode=surroundCompat`, objects mixed into the floor). The engine package
  depends on AetherEngine with the `TrueHDObjectAudio` + `DTSXObjectAudio` traits
  (engine/Package.swift; LibTrueHD, MIT + Apache-2.0, comes in), and the bridge loads
  with `objectAudioRendering = .render(.l714)`: TrueHD Atmos / DTS:X rendered into a
  7.1.4 bed the Apple TV sends to an Atmos receiver as Dolby MAT (OS 26+, 48 kHz).
  Every other TrueHD / DTS-HD: `audioBridgeMode = .lossless` (7.1 PCM) when
  `AVAudioSession.maximumOutputNumberOfChannels` >= 8, else `.surroundCompat`
  (E-AC-3 5.1 for a soundbar on ARC); log `audio: objects 7.1.4, bridge X (output
  takes N channels)`. The engine's docs: these components may be subject to
  third-party patent licensing, the app shipping them is responsible (owner's call;
  App Store: see if TestFlight review passes). LibTrueHD's / AetherEngine's / libdovi's
  LICENSE + NOTICE files go inside the framework (`Licenses/`, build_aether_engine.sh).
- **Xcode 26 (2026-12-03):** GitHub's runners have Xcode 26.6 at most and AetherEngine
  7.x builds with 27: 26.6 refused two spots in `Diagnostics/PerFrameBenchmark.swift`
  (type-check time, a key path "sending" race; tvos run 47185181258, engine check
  47189406109). `tools/apple/aether_xcode26_fixes.py` rewrites them as loops after
  `-resolvePackageDependencies`; the build then runs with `-skipPackageUpdates`. A fix
  whose text is gone (another engine version) is skipped with a warning.
- Not on AetherEngine: mpv properties of any kind, `StreamOpenCheck` (the engine's
  failure carries the HTTP status: `sourceRefused (403)` in Send log), the
  Apple TV render-size steps, the guide's preview / Multiview.

## Send log

`PlayerEngine: AetherEngine ready (AetherEngine 7.78.0) on tvOS 26.x · choice auto`
or `... not used (needs iOS / tvOS 18 ...)` / `(not in this build)`;
`PlayerEngine: <channel> plays with AetherEngine (...)`; `PlayerEngine: <channel>
did not open with AetherEngine: <kind>: mpv plays it`; `Aether[full screen]: ...`
(open failures, ended, resets, session errors); `AetherEngine: ...` (the engine's
own lines); `AetherVideo: at WxH x,y (...)`.

## Checked / not checked yet

- **Apple TV 1160 on Game Room (2026-12-03, LOG-2WYQKG):** the engine compiled
  (Xcode 26.6 + the fixes), loaded on tvOS 26.6.1 (`AetherEngine ready`), and played
  Krampus 4K Dolby Vision (P7 -> 8.1 native route): the TV switched to Dolby Vision at
  24 Hz; two provider 403s mid-file, the engine reconnected each in 1 s. Owner: "everything
  else is flawless". Live channels all stayed on mpv then (preview hand-over, fixed above).
- **1164 (LOG-L4NRG6 / LOG-HA4QAM):** Atmos with heights worked (TrueHD Atmos regressed onto
  7.1.4, ipcm, LFE + 11 objects). Live channels open on AetherEngine from the preview. The
  first live PQ master (ESPN 2 4K) came back `-11868` and the engine latched the refusal for
  the process (`panelRefusedHDRMaster`): every later title, Dolby Vision included, was served
  SDR until the app left the screen (AE#588 clears it on a foreground return; AE#887 withdraws
  it on an HDR headroom reading, which this panel never gives: EDR stays 1.00).
- **1167 (LOG-7CW3VU):** the bridge sets `panelIsInHDRMode = matchContentEnabled &&
  AVPlayer.eligibleForHDRPlayback`, so a refusal is never latched (`shouldLatchPanelRefusal`
  skips host-asserted panels): "the process does not latch the refusal (#887)". Every live
  4K HDR10 master (50 / 59.94 fps) is still refused `-11868` within ms and falls back to the
  media playlist, which AVPlayer tone-maps (looks flat); DV films (24 fps) are accepted. The
  owner's Apple TV output was 4K Dolby Vision 60 (Match Content on, HDMI check passed, the
  TV offers 4K HDR / DV 60): next test = output 4K HDR, live HDR10 again. His "bland HDR10"
  was the Sony Bravia's HDR10 picture preset (fixed in the TV), not the app.
- **Telemetry (1167+):** the bridge forwards `LiveTelemetry` (`telemetry` event,
  `AetherTelemetry`): bitrate, buffer, dropped frames, and the provider's bytes
  (`demuxerBytesFetched` -> download speed from the deltas, `_withDownloadRate`).
  `networkThroughputMbps` on the engine's own routes is AVPlayer reading the loopback server
  (1167 overlay: 1731.7 Mbps on a 1 Gbit/s box), so it is only used on the remote-HLS bypass.
- **iPhone: owner-confirmed 2026-12-12** (his wife's iPhone): a 4K HDR10 channel (HEVC 50 fps)
  on mpv beside AetherEngine: "Yes I do see the difference actually". mpv tone-maps HDR to SDR on
  iPhone / iPad (`hwdec-image-format nv12`), so its Data pool line reads "HDR10 (shown as SDR)"
  there (`DesktopStreamStats.hdr`); AetherEngine shows the HDR.
- **Not yet:** live HDR10 accepted (above), iPhone 8 / iOS 16 never loading the framework, Rebuffers from the engine's phases (#32 assumes `rebuffering` /
  `stalled(...)`), one App Store validation.
