// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only
//
// The app's way into AetherEngine. Loaded at run time by the vesper_aether
// plugin (VesperAetherPlugin.swift) on iOS / tvOS 18+, found by its
// Objective-C name `VesperAetherBridge` and called through the plugin's
// @objc protocol `VesperAetherCalls`: the selectors below must stay the same
// on both sides. Nothing here talks to Flutter: the plugin owns the channel,
// the bridge only takes dictionaries and gives dictionaries back.
//
// One AetherEngine per player id (the app's full-screen player). Events go
// out as dictionaries with a "type" (state, time, tracks, video, sub, error,
// ended, log); dev-notes/aether-engine.md lists them with the Dart side
// (lib/services/aether/aether_player.dart).
//
// Written against AetherEngine 7.78's documented API (docs/api.md). Values
// whose exact Swift type the docs leave open go out as `Any` (any number
// bridges to NSNumber) and optionals are read through `opt(_:)`, so a field
// being optional or not changes nothing here.

import AVFoundation
import AVKit
import AetherEngine
import Combine
import UIKit

/// `v` as an optional, whether it was one or not.
@inline(__always) func opt<T>(_ v: T?) -> T? { v }

/// A value for a dictionary: NSNull for nil.
@inline(__always) func any(_ v: Any?) -> Any { v ?? NSNull() }

@MainActor
@objc(VesperAetherBridge)
public final class VesperAetherBridge: NSObject {
  private var sessions: [Int: AetherSession] = [:]
  private var logSink: (([String]) -> Void)?
  private var logTimer: Timer?

  // Engine log lines arrive on any thread (EngineLog.handler).
  nonisolated(unsafe) private static var pending: [String] = []
  nonisolated(unsafe) private static var dropped = 0
  nonisolated(unsafe) private static let lock = NSLock()

  public override init() {
    super.init()
    EngineLog.handler = { line in
      VesperAetherBridge.lock.lock()
      if VesperAetherBridge.pending.count < 400 {
        VesperAetherBridge.pending.append(line)
      } else {
        VesperAetherBridge.dropped += 1
      }
      VesperAetherBridge.lock.unlock()
    }
  }

  @objc(versionString)
  public func versionString() -> String {
    "AetherEngine \(AetherEngine.version)"
  }

  /// The app's Send log gets the engine's lines, once a second, at most 60
  /// at a time.
  @objc(setLogSink:)
  public func setLogSink(_ sink: @escaping ([String]) -> Void) {
    logSink = sink
    logTimer?.invalidate()
    logTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.flushLog() }
    }
  }

  private func flushLog() {
    VesperAetherBridge.lock.lock()
    var lines = VesperAetherBridge.pending
    let dropped = VesperAetherBridge.dropped
    VesperAetherBridge.pending.removeAll(keepingCapacity: true)
    VesperAetherBridge.dropped = 0
    VesperAetherBridge.lock.unlock()
    guard !lines.isEmpty || dropped > 0 else { return }
    var extra = dropped
    if lines.count > 60 {
      extra += lines.count - 60
      lines = Array(lines.prefix(60))
    }
    if extra > 0 { lines.append("(\(extra) more engine lines not kept)") }
    logSink?(lines)
  }

  /// A new engine for player [id]; its picture view (the plugin places it
  /// behind the Flutter view). Nil when the engine can't start.
  @objc(create:events:)
  public func create(_ id: Int, events: @escaping ([String: Any]) -> Void) -> UIView? {
    sessions[id]?.close()
    do {
      let session = try AetherSession(id: id, send: events)
      sessions[id] = session
      return session.view
    } catch {
      events(["type": "log", "text": "engine could not start: \(error)"])
      return nil
    }
  }

  @objc(call:method:args:reply:)
  public func call(
    _ id: Int, method: String, args: [String: Any], reply: @escaping (Any?) -> Void
  ) {
    guard let session = sessions[id] else {
      reply(["ok": false, "kind": "noPlayer", "message": "No player \(id)"])
      return
    }
    session.handle(method, args, reply)
  }

  @objc(dispose:)
  public func dispose(_ id: Int) {
    sessions.removeValue(forKey: id)?.close()
  }
}

/// One player: an AetherEngine, its view and what it tells the app.
@MainActor
final class AetherSession {
  let id: Int
  let engine: AetherEngine
  let view: AetherPlayerView
  private let send: ([String: Any]) -> Void
  private var bag = Set<AnyCancellable>()
  private var ticker: Timer?
  private var loadTask: Task<Void, Never>?
  private var loading = false
  private var closed = false
  private var tick = 0
  private var lastLines: [String] = []
  private var lastVideo: [String: String] = [:]
  private var tracksQueued = false
  private var lastState = ""
  private var resets: [Date] = []

  init(id: Int, send: @escaping ([String: Any]) -> Void) throws {
    self.id = id
    self.send = send
    engine = try AetherEngine()
    view = AetherPlayerView()
    view.backgroundColor = .black
    view.isUserInteractionEnabled = false
    // Read when a load starts (api.md "What must be set before load()").
    engine.logTag = "vesper-\(id)"
    // The bare player layer, no AVPlayerViewController: the engine turns
    // the audio session on after the TV's mode switch (AE#1110).
    engine.nativeAudioSessionActivationEnabled = true
    // No subtitle offset control in the app: no second read of a remote
    // MKV for cues ahead (api.md "Cue retention", AE#1015).
    engine.maximumSubtitleAdvanceSeconds = 0
    // The app sizes the view for its picture modes (Fit, Stretched, Crop,
    // zooms): the picture fills whatever box it gets.
    engine.videoGravity = .resize
    engine.bind(view: view)
    subscribe()
    ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.onTick() }
    }
  }

  func close() {
    guard !closed else { return }
    closed = true
    loadTask?.cancel()
    ticker?.invalidate()
    ticker = nil
    bag.removeAll()
    engine.stop()
    engine.unbind(view: view)
    view.removeFromSuperview()
  }

  // MARK: Events

  private func subscribe() {
    engine.$state
      .sink { [weak self] value in
        // @Published sends before the property changes: read on the next turn.
        DispatchQueue.main.async { self?.onState(String(describing: value)) }
      }
      .store(in: &bag)
    engine.$playbackPhase
      .sink { [weak self] _ in DispatchQueue.main.async { self?.sendState() } }
      .store(in: &bag)
    engine.$audioTracks
      .sink { [weak self] _ in self?.queueTracks() }
      .store(in: &bag)
    engine.$subtitleTracks
      .sink { [weak self] _ in self?.queueTracks() }
      .store(in: &bag)
    engine.$activeAudioTrackIndex
      .sink { [weak self] _ in self?.queueTracks() }
      .store(in: &bag)
    engine.$activeSubtitleTrackIndex
      .sink { [weak self] _ in self?.queueTracks() }
      .store(in: &bag)
    // The 1 Hz network / buffer snapshot (download speed, bitrate, buffer,
    // dropped frames) for the Data pool and its overlay (owner, 1164: the
    // overlay showed "Measuring" and zeros on AetherEngine).
    engine.diagnostics.$liveTelemetry
      .receive(on: DispatchQueue.main)
      .sink { [weak self] t in self?.sendTelemetry(t) }
      .store(in: &bag)
    engine.$hasFirstFrameReadyForDisplay
      .sink { [weak self] first in
        guard opt(first) == true else { return }
        DispatchQueue.main.async {
          self?.send(["type": "firstFrame"])
          self?.sendVideo(force: true)
        }
      }
      .store(in: &bag)
    // A live session the engine can't revive itself (api.md "Live: the
    // retune request"): back off, ask it to renew the source; past three in
    // a minute, or refused, the app's own reconnects take over.
    engine.liveSourceReset
      .sink { [weak self] _ in self?.onLiveReset() }
      .store(in: &bag)
    // tvOS drops a video session in the background, iOS a paused one after
    // its grace window: back on screen the picture comes back at its place.
    NotificationCenter.default
      .publisher(for: UIApplication.didBecomeActiveNotification)
      .sink { [weak self] _ in self?.restoreIfNeeded() }
      .store(in: &bag)
  }

  private func onState(_ state: String) {
    guard !closed else { return }
    if state != lastState {
      lastState = state
      if state.hasPrefix("ended") {
        send(["type": "ended"])
      } else if state.hasPrefix("error"), !loading {
        // A session that died after its load returned (load's own failure
        // goes back as the open's answer).
        send(errorEvent(fallback: state))
      }
    }
    sendState()
  }

  private func sendState() {
    guard !closed else { return }
    send([
      "type": "state",
      "state": String(describing: engine.state),
      "phase": String(describing: engine.playbackPhase),
    ])
  }

  private func errorEvent(fallback: String, error: Error? = nil) -> [String: Any] {
    let info = opt(engine.errorInfo)
    return [
      "type": "error",
      "kind": info?.kind.rawValue ?? "loadFailed",
      "message": info?.message ?? error.map { "\($0.localizedDescription)" } ?? fallback,
      "domain": any(info?.underlyingDomain),
      "code": any(info?.underlyingCode),
    ]
  }

  private func queueTracks() {
    guard !tracksQueued else { return }
    tracksQueued = true
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.closed else { return }
      self.tracksQueued = false
      self.send([
        "type": "tracks",
        "audio": self.engine.audioTracks.map(Self.track),
        "sub": self.engine.subtitleTracks.map(Self.track),
        "audioActive": any(opt(self.engine.activeAudioTrackIndex)),
        "subActive": any(opt(self.engine.activeSubtitleTrackIndex)),
      ])
    }
  }

  private static func track(_ t: TrackInfo) -> [String: Any] {
    [
      "id": t.id,
      "name": any(opt(t.name)),
      "codec": any(opt(t.codec)),
      "language": any(opt(t.language)),
      "channels": any(opt(t.channels)),
      "default": any(opt(t.isDefault)),
      "forced": any(opt(t.isForced)),
      "hearingImpaired": any(opt(t.isHearingImpaired)),
      "commentary": any(opt(t.isCommentary)),
      "atmos": any(opt(t.isAtmos)),
      "dtsx": any(opt(t.isDTSX)),
      "profile": any(opt(t.profile)),
      "external": any(opt(t.isExternal)),
    ]
  }

  private func sendTelemetry(_ t: LiveTelemetry?) {
    guard !closed, let t else { return }
    var e: [String: Any] = ["type": "telemetry"]
    // What came from the provider: the demuxer's bytes on the engine's own
    // routes. `networkThroughputMbps` there is AVPlayer reading the engine's
    // loopback server (owner's 1167 overlay: "1731.7 Mbps" on a 1 Gbit/s
    // Apple TV), so it only counts on the remote-HLS bypass (no demuxer).
    let fetched = t.demuxerBytesFetched
    if fetched > 0 {
      e["fetched"] = fetched
    } else if let v = t.networkThroughputMbps {
      e["net"] = v
    }
    if let v = t.averageBitrateMbps { e["avg"] = v }
    if let v = t.instantBitrateMbps { e["inst"] = v }
    if let v = t.forwardBufferSeconds { e["buf"] = v }
    if let v = t.droppedFrameCount { e["drop"] = v }
    if let v = t.observedFps { e["fps"] = v }
    e["bytes"] = fetched > 0 ? fetched : (t.networkTransferredBytes ?? 0)
    send(e)
  }

  /// The picture's facts for the badges, the Data pool and the picture
  /// modes; sent when one changes (polled once a second).
  private func sendVideo(force: Bool = false) {
    let facts: [String: Any] = [
      "w": any(opt(engine.sourceVideoWidth)),
      "h": any(opt(engine.sourceVideoHeight)),
      "par": any(opt(engine.sourceVideoPixelAspectRatio)),
      "format": String(describing: engine.videoFormat),
      "sourceFormat": String(describing: engine.sourceVideoFormat),
      "dvProfile": any(opt(engine.sourceDVProfile)),
      "codec": any(opt(engine.sourceVideoCodecName)),
      "fps": any(opt(engine.sourceVideoFrameRate)),
      "bitrate": any(opt(engine.sourceVideoBitrate)),
      "videoDecoder": any(opt(engine.activeVideoDecoder)),
      "audioDecoder": any(opt(engine.activeAudioDecoder)),
      "route": String(describing: engine.videoRoute),
      "audioDelivery": String(describing: engine.audioDelivery),
      "container": any(opt(engine.sourceContainerFormat)),
    ]
    var flat: [String: String] = [:]
    for (k, v) in facts { flat[k] = "\(v)" }
    guard force || flat != lastVideo else { return }
    lastVideo = flat
    var event = facts
    event["type"] = "video"
    send(event)
  }

  private func onTick() {
    guard !closed else { return }
    tick += 1
    // Subtitles: the cues showing at the picture's time (10 times a second).
    var lines: [String] = []
    if engine.isSubtitleActive {
      let t = engine.sourceTime
      for cue in engine.subtitleCues where cue.startTime <= t && t < cue.endTime {
        let text = opt(cue.text) ?? opt(cue.recognizedText)?.text
        if let text, !text.isEmpty { lines.append(text) }
      }
    }
    if lines != lastLines {
      lastLines = lines
      send(["type": "sub", "lines": lines])
    }
    // Time four times a second.
    if tick % 3 == 0 {
      var time: [String: Any] = [
        "type": "time",
        "pos": engine.currentTime,
        "dur": engine.duration,
        "buf": engine.bufferedPosition,
        "live": engine.isLive,
      ]
      if engine.isLive {
        time["edge"] = any(opt(engine.liveEdgeTime))
        time["behind"] = any(opt(engine.behindLiveSeconds))
        if let range = opt(engine.seekableLiveRange) {
          time["lo"] = range.lowerBound
          time["hi"] = range.upperBound
        }
      }
      send(time)
    }
    if tick % 10 == 0 { sendVideo() }
  }

  private func onLiveReset() {
    guard !closed else { return }
    let now = Date()
    resets = resets.filter { now.timeIntervalSince($0) < 60 } + [now]
    let count = resets.count
    send(["type": "log", "text": "live source reset (\(count) in the last minute)"])
    if count > 3 {
      send(["type": "ended", "why": "liveSourceReset"])
      return
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + Double(count) * 2) { [weak self] in
      guard let self, !self.closed else { return }
      Task { @MainActor in
        let renewed = (try? await self.engine.retryLiveSourceRecovery()) ?? false
        self.send(["type": "log", "text": "source renewal \(renewed ? "accepted" : "refused")"])
        if !renewed { self.send(["type": "ended", "why": "liveSourceReset"]) }
      }
    }
  }

  private func restoreIfNeeded() {
    guard !closed, !loading, engine.needsForegroundVideoRestore else { return }
    send(["type": "log", "text": "back on screen: the picture comes back"])
    Task { @MainActor in _ = try? await self.engine.reloadAtCurrentPosition() }
  }

  // MARK: Commands

  func handle(_ method: String, _ a: [String: Any], _ reply: @escaping (Any?) -> Void) {
    switch method {
    case "open":
      open(a, reply)
      return
    case "play":
      Task { @MainActor in _ = try? await self.engine.play() }
    case "pause":
      Task { @MainActor in _ = try? await self.engine.pause() }
    case "seek":
      let to = (a["seconds"] as? Double) ?? 0
      Task { @MainActor in _ = try? await self.engine.seek(to: to) }
    case "liveEdge":
      Task { @MainActor in _ = try? await self.engine.seekToLiveEdge(offsetSeconds: 0) }
    case "rate":
      let rate = (a["rate"] as? Double) ?? 1
      Task { @MainActor in _ = try? await self.engine.setRate(.init(rate)) }
    case "volume":
      let volume = (a["volume"] as? Double) ?? 1
      engine.volume = .init(volume)
    case "audioDelay":
      let seconds = (a["seconds"] as? Double) ?? 0
      Task { @MainActor in _ = try? await self.engine.setAudioDelay(.init(seconds)) }
    case "audioTrack":
      if let index = a["index"] as? Int {
        Task { @MainActor in _ = try? await self.engine.selectAudioTrack(index: index) }
      }
    case "subtitleTrack":
      let index = (a["index"] as? Int) ?? -1
      Task { @MainActor in
        if index < 0 {
          _ = try? await self.engine.clearSubtitle()
        } else {
          _ = try? await self.engine.selectSubtitleTrack(index: index)
        }
      }
    case "stop":
      loadTask?.cancel()
      loading = false
      engine.stop()
    default:
      reply(["ok": false, "kind": "unknownMethod", "message": method])
      return
    }
    reply(["ok": true])
  }

  private func open(_ a: [String: Any], _ reply: @escaping (Any?) -> Void) {
    loadTask?.cancel()
    guard let link = a["url"] as? String, let url = URL(string: link) else {
      reply(["ok": false, "kind": "badLink", "message": "The link can't be read"])
      return
    }
    var options = LoadOptions()
    options.httpHeaders = (a["headers"] as? [String: String]) ?? [:]
    let live = (a["live"] as? Bool) ?? false
    options.isLive = live
    if live, let dvr = a["dvr"] as? Double, dvr > 0 {
      options.dvrWindowSeconds = dvr
    }
    // The cushion behind live (Settings > Playback > Live buffer, at least
    // 4 s: PlayerEngine.liveCushionSeconds). The engine's own join held
    // ~1.5-2 s and stalled on a slow, bursty provider (LOG-CSS4JW).
    if live, let cushion = a["liveCushion"] as? Double, cushion > 0 {
      options.liveEdgeCushionSeconds = cushion
      send(["type": "log", "text": "live cushion \(cushion) s behind live"])
    }
    options.autoplay = (a["autoplay"] as? Bool) ?? true
    if let languages = a["audioLanguages"] as? [String], !languages.isEmpty {
      options.preferredAudioLanguages = languages
    }
    // The viewer's audio delay (Settings > Playback > Audio delay) from the
    // first frame; a later change goes through setAudioDelay.
    if let delay = a["audioDelay"] as? Double, delay != 0 {
      options.audioDelaySeconds = delay
    }
    // Picture subtitles (PGS, DVB, DVD) read as text, so the app's own
    // subtitle style draws them (AE#1114).
    options.recognizesBitmapSubtitleText = true
    // A live picture that stops moving is rebuilt (bounded).
    if live { options.nativeVideoFrameRecovery = true }
    // TrueHD Atmos and DTS:X with their heights, rendered into a 7.1.4 bed
    // the Apple TV sends to an Atmos receiver as Dolby MAT (owner,
    // 2026-12-03: Krampus' TrueHD Atmos reached the receiver as E-AC-3 5.1).
    // Needs the package traits (Package.swift); OS 26+, 48 kHz, else the
    // bridge below.
    options.objectAudioRendering = .render(.l714)
    // Every other TrueHD / DTS-HD track: lossless 7.1 PCM when the HDMI
    // output takes 8 channels (a receiver), else E-AC-3 5.1, which a soundbar
    // on the TV's ARC still gets as surround.
    let outputs = AVAudioSession.sharedInstance().maximumOutputNumberOfChannels
    options.audioBridgeMode = outputs >= 8 ? .lossless : .surroundCompat
    send(["type": "log", "text": "audio: objects 7.1.4, bridge \(options.audioBridgeMode.rawValue) (output takes \(outputs) channels)"])
    #if os(tvOS)
      // tvOS: the Apple TV's own Match Content switch (Settings > Video and
      // Audio); the engine writes the HDR / frame rate criteria itself.
      if let window = UIApplication.shared.connectedScenes
        .compactMap({ $0 as? UIWindowScene }).flatMap({ $0.windows }).first
      {
        options.matchContentEnabled = window.avDisplayManager.isDisplayCriteriaMatchingEnabled
      }
      // An HDR-capable TV with Match Content on presents HDR for an HDR
      // title (the engine switches it). Said to the engine, so one refused
      // HDR master isn't remembered for the whole run: owner's 1164
      // (LOG-HA4QAM): a live PQ channel's master came back -11868 and every
      // later title, Dolby Vision included, played SDR until a restart
      // (AetherEngine AE#887: that panel never raises the EDR headroom that
      // would have withdrawn it). A wrong say costs one in-place fallback.
      options.panelIsInHDRMode =
        options.matchContentEnabled && AVPlayer.eligibleForHDRPlayback
    #endif
    let start = a["start"] as? Double
    loading = true
    lastLines = []
    lastVideo = [:]
    resets = []
    send(["type": "sub", "lines": [String]()])
    loadTask = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        if let start {
          _ = try await self.engine.load(url: url, startPosition: start, options: options)
        } else {
          _ = try await self.engine.load(url: url, options: options)
        }
        self.loading = false
        reply(["ok": true])
        self.sendState()
        self.sendVideo(force: true)
      } catch is CancellationError {
        self.loading = false
        reply(["ok": false, "cancelled": true])
      } catch {
        self.loading = false
        var answer = self.errorEvent(fallback: "\(error)", error: error)
        answer["ok"] = false
        answer.removeValue(forKey: "type")
        reply(answer)
      }
    }
  }
}
