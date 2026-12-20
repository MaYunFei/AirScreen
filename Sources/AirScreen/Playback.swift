import AppKit
import AVFoundation
import VLCKit
import MediaSamples
import AirScreenCore

struct MediaPlaybackState { let status: String; let duration: Double; let position: Double; let rate: Float; let live: Bool }

final class Playback: NSObject, NSWindowDelegate, VLCMediaPlayerDelegate {
    private let decoder = ASMediaSamples()
    private let video = AVSampleBufferDisplayLayer()
    private let audio = AVSampleBufferAudioRenderer()
    private let clock = AVSampleBufferRenderSynchronizer()
    private var hls: AVPlayer?
    private var hlsLayer: AVPlayerLayer?
    private var hlsRelay: HLSPlaylistRelay?
    private var hlsDisplay: NSKeyValueObservation?
    private var hlsStatus: NSKeyValueObservation?
    private var hlsTime: Any?
    private var hlsEnd: NSObjectProtocol?
    private var hlsControl: NSKeyValueObservation?
    private var hlsStall: NSObjectProtocol?
    private var vlcPlayer: VLCMediaPlayer?
    private var vlcView: NSView?
    private var vlcSourceURL: URL?
    private var vlcPendingPosition: Float?
    private var vlcPauseAfterStart = false
    // Frozen-frame covers kept on top of the video view while a restarted
    // VLCKit player buffers its first frame after a seek, so the seek does
    // not flash black. Removed (and their players stopped) on first frame.
    private var vlcCoverViews: [NSView] = []
    private var vlcCoverPlayers: [VLCMediaPlayer] = []
    private var vlcSnapshotCoverView: NSImageView?
    private var vlcPendingRestart: (fraction: Float, target: Double, token: UUID, path: String)?
    private var vlcCoverRemovalScheduled = false
    private var vlcRateRampToken = UUID()
    private var vlcRamping = false
    // libVLC skips a chunk of audio when the playback rate changes by more
    // than ~0.2x in one step (videolan#13787). Ramp rate changes in small
    // steps so switching speed does not punch a hole in the audio.
    private func rampVLCRate(to target: Float) {
        guard let player = vlcPlayer else { return }
        guard !isLive else { player.rate = 1; return }
        let token = UUID(); vlcRateRampToken = token; vlcRamping = true
        func step() {
            guard vlcPlayer === player, vlcRateRampToken == token else { return }
            let current = player.rate
            let diff = target - current
            if abs(diff) <= 0.201 {
                player.rate = target; self.vlcRamping = false; return
            }
            player.rate = current + (diff > 0 ? 0.2 : -0.2)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                guard let self = self else { return }
                step()
            }
        }
        step()
    }
    let playerEngine: PlayerEngine
    private var flvPlayback: FLVPlayback?
    private var prepareTask: Task<Void, Never>?
    private var mediaGeneration = UUID()
    private var mediaContext = MediaHTTPContext()
    private var mediaCommand: ((String) -> Void)?
    private var lastFetchError: Error?
    private var hasDisplayedVideo = false
    private var intendedPlaying = true
    private var selectedRate: Float = 1
    private(set) var isLive = false
    private var liveElapsed = 0.0
    private var lastReportTime: Date?
    private var lastReportRunning = false
    private var initialPosition: (Double, Bool)?
    private var pendingSeek: Double?
    private var speedControl: NSPopUpButton?
    private var progressControl: PlaybackProgressSlider?
    private var timelineRow: NSStackView?
    private var centerControls: NSView?
    private var centerPause: NSButton?
    private var seekButtons: [NSButton] = []
    private var seekGeneration = UUID()
    static let rates: [Float] = [0.75, 1, 1.25, 1.5, 2]
    var onState: ((MediaPlaybackState) -> Void)?
    private var origin: UInt64?
    private var dimensions = CGSize.zero
    private var volume: Float = 1
    private var senderVolume: Float = 1
    private(set) var window: NSWindow?
    var mediaTitle: String?
    private var title: String
    private let disconnect: () -> Void
    private var hasVideo = false
    private weak var audioLabel: NSTextField?
    private var picture = PictureSettings()
    private lazy var picturePanel = PicturePanel()
    private weak var pictureContainer: CALayer?
    private var sourceURL: URL?
    private var savePlan: SavePlan?
    private var volumeSlider: NSSlider?
    var clipboard: NSPasteboard = .general
    var savePicker: VideoSavePicker = SystemVideoSavePicker()
    private var saveButton: NSButton?
    private var pauseButton: NSButton?
    private var probeTask: Task<Void, Never>?
    private var sourceLease: AnyObject?
    var onPlaybackState: ((Double, Double, Bool) -> Void)?
    var onLocalVolume: ((Float) -> Void)?
    var onError: ((String) -> Void)?
    var onMediaError: ((String) -> Void)?
    var onWindowsChanged: (() -> Void)?
    // Sender-stop keep-playing: set when the AirPlay sender tears down the
    // session while a direct (HLS/MP4) source is loaded locally. Playback
    // then continues from sourceURL via the Swift-side relay until the
    // stream ends naturally or the user closes the window.
    private(set) var senderStopped = false
    private(set) var didReachEnd = false
    private(set) var endedByError = false
    var onPlaybackEnded: (() -> Void)?
    var hasDirectSource: Bool { sourceURL != nil }
    func senderDidStop() { senderStopped = true }

    init(title: String, disconnect: @escaping () -> Void, playerEngine: PlayerEngine = .avFoundation) {
        self.title = title
        self.disconnect = disconnect
        // Environment override wins (used for local A/B testing of the engines).
        if let env = ProcessInfo.processInfo.environment["AIRSCREEN_PLAYER_ENGINE"] {
            self.playerEngine = env == "avfoundation" ? .avFoundation : .vlc
        } else {
            self.playerEngine = playerEngine
        }
        super.init()
        clock.addRenderer(video)
        clock.addRenderer(audio)
        clock.delaysRateChangeUntilHasSufficientMediaData = false
        video.videoGravity = .resizeAspect
        video.backgroundColor = NSColor.black.cgColor
    }

    func setTitle(_ value: String) { title = value; window?.title = value }

    func ingest(_ frame: ReceiverFrame) {
        let first = origin == nil || window == nil
        if origin == nil { origin = frame.timestamp }
        let base = origin!
        let seconds = frame.timestamp >= base ? Double(frame.timestamp - base) / 1e9 : -Double(base - frame.timestamp) / 1e9
        let pts = CMTime(seconds: seconds, preferredTimescale: 1_000_000)
        let isVideo = frame.kind == 86
        let sample: CMSampleBuffer?
        if isVideo {
            sample = decoder.video(frame.data, at: pts)
        } else { sample = decoder.audio(frame.data, codec: frame.format, at: pts) }
        guard let buffer = sample else { return }
        if first {
            present()
            clock.setRate(1, time: CMTimeSubtract(pts, CMTime(value: 12, timescale: 100)))
        }
        if isVideo {
            hasVideo = true
            audioLabel?.isHidden = true
            if video.status == .failed { video.flush() }
            if let format = CMSampleBufferGetFormatDescription(buffer) {
                let size = CMVideoFormatDescriptionGetPresentationDimensions(format, usePixelAspectRatio: true, useCleanAperture: true)
                if size != dimensions && size.width > 0 && size.height > 0 {
                    dimensions = size
                    window?.contentAspectRatio = size
                    let bounds = window?.screen?.visibleFrame.size ?? CGSize(width: 1280, height: 800)
                    let scale = min(1, min(bounds.width * 0.8 / size.width, bounds.height * 0.75 / size.height))
                    if window?.styleMask.contains(.fullScreen) == false {
                        window?.setContentSize(CGSize(width: size.width * scale, height: size.height * scale))
                        onWindowsChanged?()
                    }
                }
            }
            if video.isReadyForMoreMediaData { video.enqueue(buffer) }
        } else {
            if audio.status == .failed { audio.flush() }
            if audio.isReadyForMoreMediaData { audio.enqueue(buffer) }
        }
    }

    func playHLS(_ url: URL, start: Double, fraction: Bool = false, context: MediaHTTPContext = MediaHTTPContext(),
                 command: @escaping (String) -> Void) {
        stopHLS()
        senderStopped = false; didReachEnd = false; endedByError = false; onPlaybackEnded = nil
        let token = UUID(); mediaGeneration = token
        sourceURL = url; mediaContext = context; mediaCommand = command
        intendedPlaying = true; selectedRate = 1; isLive = false; liveElapsed = 0
        initialPosition = (start, fraction)
        present(); pauseButton?.isHidden = false
        audioLabel?.stringValue = L("正在载入视频…"); audioLabel?.isHidden = false
        prepare(url, context: context, token: token, attempt: 0)
    }
    private func prepare(_ source: URL, context: MediaHTTPContext, token: UUID, attempt: Int) {
        prepareTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            do {
                let http = MediaHTTP(context)
                let (prefix, _) = try await http.prefix(source, limit: 16)
                try Task.checkCancellation()
                guard self.mediaGeneration == token else { return }
                let playlist = prefix.starts(with: Data("#EXTM3U".utf8))
                let flv = prefix.starts(with: Data([70,76,86,1]))
                let relay = try HLSPlaylistRelay(context: context)
                self.hlsRelay = relay; self.sourceLease = relay
                relay.onPlaylist = { [weak self] live in
                    guard let self = self, self.mediaGeneration == token else { return }
                    self.isLive = live; if live { self.selectedRate = 1; if self.intendedPlaying { self.hls?.rate = 1 } }
                    self.reportState()
                }
                relay.onFailure = { [weak self] error in
                    guard let self = self, self.mediaGeneration == token else { return }
                    self.lastFetchError = error
                }
                let local: URL? = await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in
                        relay.start(source, playlist: playlist) { continuation.resume(returning: $0) }
                    }
                } onCancel: { DispatchQueue.main.async { relay.stop() } }
                try Task.checkCancellation()
                guard self.mediaGeneration == token, var local = local else { throw URLError(.cannotConnectToHost) }
                if flv {
                    self.isLive = true
                    let adapter = try FLVPlayback(relay: relay); self.flvPlayback = adapter
                    local = try await adapter.start(local)
                }
                try Task.checkCancellation()
                guard self.mediaGeneration == token else { return }
                self.loadPlayer(local, token: token, attempt: attempt)
                if !flv {
                    self.probeTask = Task { @MainActor [weak self] in
                        let plan = try? await MediaDownload.inspect(source, context: context)
                        guard !Task.isCancelled, self?.mediaGeneration == token else { return }
                        self?.savePlan = plan; self?.refreshSaveButton()
                    }
                }
            } catch {
                guard !Task.isCancelled, self.mediaGeneration == token else { return }
                self.failOrRetry(error, token: token, attempt: attempt)
            }
        }
    }
    private func failOrRetry(_ error: Error, token: UUID, attempt: Int) {
        guard mediaGeneration == token else { return }
        if !hasDisplayedVideo, attempt < 2, MediaFailure.retryable(error), let source = sourceURL,
           !MediaHTTPContext.loopback((try? mediaContext.resolve(source))?.host ?? "localhost") {
            clearPlayer(); hlsRelay?.stop(); hlsRelay = nil; sourceLease = nil; flvPlayback = nil; lastFetchError = nil
            prepareTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: attempt == 0 ? 400_000_000 : 800_000_000)
                guard !Task.isCancelled, let self = self, self.mediaGeneration == token else { return }
                self.prepare(source, context: self.mediaContext, token: token, attempt: attempt + 1)
            }
            return
        }
        let message = MediaFailure.message(error)
        DebugLog.shared.log("playback", "fail-or-retry-final", ["message": message, "error": String(describing: error), "attempt": String(attempt), "displayed": String(hasDisplayedVideo)])
        audioLabel?.stringValue = message; audioLabel?.isHidden = false
        intendedPlaying = false; hls?.pause()
        onMediaError?(message)
        endedByError = true
        mediaCommand?("eos")
    }
    private func loadVLCPlayer(_ source: URL, token: UUID, attempt: Int) {
        clearPlayer()
        guard let surface = window?.contentView as? PlayerSurface else {
            failOrRetry(URLError(.badServerResponse), token: token, attempt: attempt); return
        }
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        view.frame = surface.bounds
        view.autoresizingMask = [.width, .height]
        if let controls = surface.controls {
            surface.addSubview(view, positioned: .below, relativeTo: controls)
        } else {
            surface.addSubview(view)
        }
        vlcView = view
        let media = VLCMedia(url: source)
        media.addOption("network-caching=1000")
        media.addOption("no-video-title-show=1")
        let player = VLCMediaPlayer()
        player.delegate = self
        player.drawable = view
        player.media = media
        player.audio?.volume = Int32(volume * senderVolume * 100)
        vlcPlayer = player
        vlcSourceURL = source
        DebugLog.shared.log("playback", "vlc-load", ["url": source.absoluteString, "attempt": String(attempt)])
        if intendedPlaying { player.play() }
        reportState()
    }
    private func loadPlayer(_ source: URL, token: UUID, attempt: Int) {
        if playerEngine == .vlc { loadVLCPlayer(source, token: token, attempt: attempt); return }
        let item = AVPlayerItem(url: source), player = AVPlayer()
        player.replaceCurrentItem(with: item)
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        pictureContainer?.addSublayer(layer)
        layer.frame = pictureContainer?.bounds ?? .zero
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        hls = player; hlsLayer = layer
        player.automaticallyWaitsToMinimizeStalling = true
        item.preferredForwardBufferDuration = isLive ? 2 : 10
        player.volume = volume * senderVolume
        hlsDisplay = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            DispatchQueue.main.async {
                guard let self = self, self.mediaGeneration == token, self.hlsLayer === layer, layer.isReadyForDisplay else { return }
                self.hasDisplayedVideo = true; self.audioLabel?.isHidden = true
                if ProcessInfo.processInfo.environment["AIRSCREEN_TRACE"] == "1" { FileHandle.standardError.write(Data("AirPlay first video frame ready\n".utf8)) }
            }
        }
        hlsStatus = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self = self, self.mediaGeneration == token, self.hls?.currentItem === item else { return }
                if item.status == .failed { DebugLog.shared.log("playback", "item-failed", ["error": String(describing: item.error as Any), "lastFetchError": String(describing: self.lastFetchError as Any)]); self.failOrRetry(self.lastFetchError ?? item.error ?? URLError(.cannotDecodeContentData), token: token, attempt: attempt) }
                else { self.reportState() }
            }
        }
        hlsControl = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            DispatchQueue.main.async { if self?.hls === player { self?.reportState() } }
        }
        hlsTime = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 2), queue: .main) { [weak self, weak player] _ in
            guard let self = self, self.mediaGeneration == token, self.hls === player else { return }
            self.reportState()
        }
        hlsEnd = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            guard let self = self, self.mediaGeneration == token else { return }
            DebugLog.shared.log("playback", "did-play-to-end", ["duration": String(item.duration.seconds), "status": String(item.status.rawValue)])
            self.didReachEnd = true
            self.intendedPlaying = false; self.mediaCommand?("eos")
            if self.senderStopped { self.onPlaybackEnded?() }
        }
        hlsStall = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] notification in
            guard let self = self, self.mediaGeneration == token else { return }
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            self.failOrRetry(self.lastFetchError ?? error ?? URLError(.networkConnectionLost), token: token, attempt: 2)
        }
        if intendedPlaying { player.playImmediately(atRate: selectedRate) }
        reportState()
    }
    private func reportStateVLC() {
        guard let player = vlcPlayer, let media = player.media else { return }
        let rawDuration = (media.length.value?.doubleValue ?? 0) / 1000
        // libVLC's HLS demuxer reports .buffering for most of steady playback;
        // readiness must be based on a parsed duration, not the Playing state,
        // or the seek slider stays disabled except while paused.
        let ready = rawDuration > 0 && player.state != .stopped && player.state != .ended && player.state != .error
        if ready && !player.isSeekable && rawDuration <= 0 { isLive = true }
        let duration = !isLive && rawDuration.isFinite ? max(0, rawDuration) : 0
        // libVLC drops rate changes made while it reports .buffering (the
        // steady state for HLS); reapply the selected rate on every report
        // so it takes effect as soon as the demuxer can apply it.
        if intendedPlaying && !isLive && !vlcRamping && abs(player.rate - selectedRate) > 0.01 { player.rate = selectedRate }
        if let initial = initialPosition, ready, (duration > 0 || isLive) {
            initialPosition = nil
            if !isLive { seekHLS(initial.1 ? initial.0 * duration : initial.0) }
        }
        let now = Date(), running = intendedPlaying && player.state != .paused && player.state != .stopped && player.state != .ended && player.state != .error
        if isLive && lastReportRunning, let last = lastReportTime { liveElapsed += max(0, now.timeIntervalSince(last)) }
        lastReportTime = now; lastReportRunning = running
        var position = isLive ? liveElapsed : (player.time.value?.doubleValue ?? 0) / 1000
        if !position.isFinite || position < 0 { position = 0 }
        if let pending = pendingSeek {
            position = pending
            if abs(((player.time.value?.doubleValue ?? 0) / 1000) - pending) < 0.75 {
                pendingSeek = nil; progressControl?.toolTip = L("播放进度")
            }
        }
        pauseButton?.title = ""
        pauseButton?.setAccessibilityLabel(intendedPlaying ? L("暂停") : L("播放"))
        let symbol = intendedPlaying ? "pause.fill" : "play.fill"
        pauseButton?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: pauseButton?.title)
        centerPause?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: pauseButton?.title)
        centerControls?.isHidden = !ready
        seekButtons.forEach { $0.isEnabled = ready && !isLive && duration > 0 }
        speedControl?.isHidden = false; speedControl?.isEnabled = ready && !isLive
        speedControl?.selectItem(at: Self.rates.firstIndex(of: selectedRate) ?? 1)
        timelineRow?.isHidden = isLive
        progressControl?.isEnabled = ready && duration > 0 && !isLive
        if progressControl?.isScrubbing != true {
            progressControl?.maxValue = max(1, duration)
            progressControl?.doubleValue = max(0, position)
        }
        progressControl?.updateTime(duration: duration)
        refreshSaveButton()
        DebugLog.shared.log("playback", "state", ["engine": "vlc", "position": String(position), "duration": String(duration), "rate": String(player.rate), "control": String(player.state.rawValue)])
        let status = !intendedPlaying ? "PAUSED_PLAYBACK" : (!ready || !running ? "TRANSITIONING" : "PLAYING")
        let rate = intendedPlaying ? (isLive ? 1 : selectedRate) : 0
        onPlaybackState?(duration, max(0, position), intendedPlaying)
        onState?(MediaPlaybackState(status: status, duration: duration, position: max(0, position), rate: rate, live: isLive))
        mediaCommand?("state \(duration) \(max(0, position)) \(rate) \(ready ? 1 : 0) \(running ? 1 : 0)")
    }
    private func reportState() {
        if vlcPlayer != nil { reportStateVLC(); return }
        guard let player = hls, let item = player.currentItem else { return }
        if ProcessInfo.processInfo.environment["AIRSCREEN_SEEK_TRACE"] == "1" {
            let ranges = item.loadedTimeRanges.map { "\($0.timeRangeValue.start.seconds)+\($0.timeRangeValue.duration.seconds)" }.joined(separator: ",")
            fputs("Playback actual=\(player.currentTime().seconds) rate=\(player.rate) control=\(player.timeControlStatus.rawValue) ready=\(item.status.rawValue) keepUp=\(item.isPlaybackLikelyToKeepUp) empty=\(item.isPlaybackBufferEmpty) ranges=\(ranges)\n", stderr)
        }
        let ready = item.status == .readyToPlay
        let rawDuration = item.duration.seconds
        if ready && rawDuration.isInfinite { isLive = true }
        let duration = !isLive && rawDuration.isFinite ? max(0, rawDuration) : 0
        if let initial = initialPosition, ready, (duration > 0 || isLive) {
            initialPosition = nil
            if !isLive { seekHLS(initial.1 ? initial.0 * duration : initial.0) }
        }
        let now = Date(), running = player.timeControlStatus == .playing
        if isLive && lastReportRunning, let last = lastReportTime { liveElapsed += max(0, now.timeIntervalSince(last)) }
        lastReportTime = now; lastReportRunning = running
        var position = isLive ? liveElapsed : player.currentTime().seconds
        if !position.isFinite { position = 0 }
        // A slow seek is still pending; do not publish the old position simply
        // because a timer expired. Completion of the latest seek owns this state.
        if let pending = pendingSeek { position = pending }
        pauseButton?.title = ""
        pauseButton?.setAccessibilityLabel(intendedPlaying ? L("暂停") : L("播放"))
        let symbol = intendedPlaying ? "pause.fill" : "play.fill"
        pauseButton?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: pauseButton?.title)
        centerPause?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: pauseButton?.title)
        centerControls?.isHidden = !ready
        seekButtons.forEach { $0.isEnabled = ready && !isLive && duration > 0 }
        speedControl?.isHidden = false; speedControl?.isEnabled = ready && !isLive
        speedControl?.selectItem(at: Self.rates.firstIndex(of: selectedRate) ?? 1)
        timelineRow?.isHidden = isLive
        progressControl?.isEnabled = ready && duration > 0 && !isLive
        if progressControl?.isScrubbing != true {
            progressControl?.maxValue = max(1, duration)
            progressControl?.doubleValue = max(0, position)
        }
        progressControl?.updateTime(duration: duration)
        refreshSaveButton()
        let accessEvent = item.accessLog()?.events.last
        DebugLog.shared.log("playback", "state", ["position": String(position), "duration": String(duration), "rate": String(player.rate), "control": String(player.timeControlStatus.rawValue), "droppedFps": String(accessEvent?.numberOfDroppedVideoFrames ?? -1), "stalls": String(accessEvent?.numberOfStalls ?? -1), "bufferEmpty": String(item.isPlaybackBufferEmpty), "keepUp": String(item.isPlaybackLikelyToKeepUp), "bufferedAhead": String(item.loadedTimeRanges.map { $0.timeRangeValue.end.seconds }.max().map { max(0, $0 - position) } ?? -1)])
        let status = !intendedPlaying ? "PAUSED_PLAYBACK" : (!ready || player.timeControlStatus != .playing ? "TRANSITIONING" : "PLAYING")
        let rate = intendedPlaying ? (isLive ? 1 : selectedRate) : 0
        onPlaybackState?(duration, max(0, position), intendedPlaying)
        onState?(MediaPlaybackState(status: status, duration: duration, position: max(0, position), rate: rate, live: isLive))
        mediaCommand?("state \(duration) \(max(0, position)) \(rate) \(ready ? 1 : 0) \(running ? 1 : 0)")
    }
    // Recreate the VLCKit player at the target position for a reliable seek.
    // If a snapshot of the current frame was captured, it is shown as a cover
    // on top while the fresh player buffers, so the seek does not flash black.
    private func restartVLCPlayer(fraction: Float, target: Double, token: UUID, snapshotImage: NSImage?) {
        guard let oldPlayer = vlcPlayer, let url = vlcSourceURL, let surface = window?.contentView as? PlayerSurface else { return }
        let previousSnapshotCover = vlcSnapshotCoverView
        let media = VLCMedia(url: url)
        media.addOption("network-caching=1000")
        media.addOption("no-video-title-show=1")
        let fresh = VLCMediaPlayer()
        fresh.delegate = self
        let newView = NSView()
        newView.wantsLayer = true
        newView.layer?.backgroundColor = NSColor.black.cgColor
        newView.frame = vlcView?.frame ?? surface.bounds
        newView.autoresizingMask = [.width, .height]
        if let currentView = vlcView {
            surface.addSubview(newView, positioned: .below, relativeTo: currentView)
        } else if let controls = surface.controls {
            surface.addSubview(newView, positioned: .below, relativeTo: controls)
        } else {
            surface.addSubview(newView)
        }
        if let image = snapshotImage {
            let cover = NSImageView(image: image)
            cover.imageScaling = .scaleAxesIndependently
            // Fit the video frame inside the view (letterbox like the video itself).
            let bounds = newView.frame
            let scale = min(bounds.width / max(image.size.width, 1), bounds.height / max(image.size.height, 1))
            let size = NSSize(width: floor(image.size.width * scale), height: floor(image.size.height * scale))
            cover.frame = NSRect(x: bounds.minX + (bounds.width - size.width) / 2, y: bounds.minY + (bounds.height - size.height) / 2, width: size.width, height: size.height)
            cover.autoresizingMask = [.width, .height]
            surface.addSubview(cover, positioned: .above, relativeTo: newView)
            vlcSnapshotCoverView = cover
        }
        // The snapshot (if any) now hides the transition; stop and remove the
        // old player and its view underneath it.
        oldPlayer.delegate = nil; oldPlayer.stop()
        if let oldView = vlcView, oldView !== newView { oldView.removeFromSuperview() }
        previousSnapshotCover?.removeFromSuperview()
        for view in vlcCoverViews { view.removeFromSuperview() }
        for player in vlcCoverPlayers { player.delegate = nil; player.stop() }
        vlcCoverViews.removeAll(); vlcCoverPlayers.removeAll()
        vlcView = newView
        fresh.drawable = newView
        fresh.media = media
        fresh.audio?.volume = Int32(volume * senderVolume * 100)
        vlcPlayer = fresh
        vlcPendingPosition = fraction
        vlcPauseAfterStart = !intendedPlaying
        vlcCoverRemovalScheduled = false
        fresh.position = fraction
        fresh.play()
        DebugLog.shared.log("playback", "vlc-restarted", ["target": String(target), "snapshot": snapshotImage != nil ? "true" : "false"])
        reportState()
    }
    func seekHLS(_ seconds: Double) {
        guard !isLive, seconds.isFinite && seconds >= 0 else { return }
        if let player = vlcPlayer {
            let duration = (player.media?.length.value?.doubleValue ?? 0) / 1000
            guard duration > 0, let url = vlcSourceURL else { initialPosition = (seconds, false); return }
            let target = min(seconds, duration)
            let fraction = Float(target / duration)
            let currentPosition = (player.time.value?.doubleValue ?? 0) / 1000
            if abs(currentPosition - target) < 0.5 { reportState(); return }
            let token = UUID(); seekGeneration = token
            pendingSeek = target
            progressControl?.toolTip = L("正在定位…")
            DebugLog.shared.log("playback", "seek", ["engine": "vlc", "target": String(target), "mode": "restart-snapshot"])
            // Recreate the player session at the target (in-place libVLC HLS
            // seeks often freeze the video pipeline while audio continues).
            // First snapshot the current frame so it can cover the restart
            // instead of flashing black; fall back to a plain restart on
            // timeout if no snapshot arrives.
            let path = NSTemporaryDirectory() + "airsreen-seek-\(token.uuidString).png"
            // saveVideoSnapshotAt throws an uncaught NSException when there is
            // no video output yet, so only snapshot once frames were actually
            // presented; otherwise restart immediately without a cover frame.
            let canSnapshot = player.hasVideoOut && (player.media?.statistics.displayedPictures ?? 0) > 0
            if canSnapshot {
                vlcPendingRestart = (fraction, target, token, path)
                player.saveVideoSnapshot(at: path, withWidth: 0, andHeight: 0)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self, weak player] in
                    guard let self = self, let player = player, self.vlcPlayer === player,
                          let pending = self.vlcPendingRestart, pending.token == token else { return }
                    self.vlcPendingRestart = nil
                    self.restartVLCPlayer(fraction: pending.fraction, target: pending.target, token: token, snapshotImage: player.lastSnapshot ?? NSImage(contentsOfFile: pending.path))
                }
            } else {
                restartVLCPlayer(fraction: fraction, target: target, token: token, snapshotImage: nil)
            }
            reportState()
            return
        }
        guard let player = hls, let duration = player.currentItem?.duration.seconds, duration.isFinite && duration > 0 else {
            initialPosition = (seconds, false); return
        }
        let target = min(seconds, duration)
        DebugLog.shared.log("playback", "seek", ["target": String(target)])
        pendingSeek = target
        progressControl?.toolTip = L("正在定位…")
        let token = UUID(); seekGeneration = token
        // Suspend the old read/render pipeline before repositioning. Resume only
        // the newest seek and respect pause commands received while it was pending.
        player.pause()
        let tolerance = CMTime(seconds: 0.25, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self, weak player] finished in
            DispatchQueue.main.async {
                guard let self = self, self.hls === player, self.seekGeneration == token else { return }
                DebugLog.shared.log("playback", "seek completed", ["finished": String(finished), "actual": String(player?.currentTime().seconds ?? 0)])
                self.pendingSeek = nil
                self.progressControl?.toolTip = finished ? L("播放进度") : L("此次定位未完成，请重试")
                if self.intendedPlaying {
                    player?.defaultRate = self.selectedRate
                    player?.play()
                }
                self.reportState()
            }
        }
    }
    func setRateHLS(_ playing: Bool) {
        intendedPlaying = playing
        if let player = vlcPlayer {
            if playing {
                rampVLCRate(to: isLive ? 1 : selectedRate)
                player.play()
                if window?.isMiniaturized == true || window?.isVisible == false { bringToFront() }
            } else { player.pause() }
            reportState()
            return
        }
        if playing {
            hls?.playImmediately(atRate: isLive ? 1 : selectedRate)
            if window?.isMiniaturized == true || window?.isVisible == false { bringToFront() }
        } else { hls?.pause() }
        reportState()
    }
    @discardableResult func setSpeed(_ rate: Float, resume: Bool = true) -> Bool {
        guard rate >= 0.25, rate <= 4, !isLive || rate == 1 else { return false }
        // A sender's ordinary Play(1) resumes the locally selected speed.
        if rate != 1 { selectedRate = rate }
        if resume { setRateHLS(true) }; return true
    }
    private func clearPlayer() {
        if let player = vlcPlayer {
            player.delegate = nil; player.stop(); vlcPlayer = nil
        }
        vlcView?.removeFromSuperview(); vlcView = nil
        vlcSnapshotCoverView?.removeFromSuperview(); vlcSnapshotCoverView = nil
        vlcPendingRestart = nil
        for cover in vlcCoverPlayers { cover.delegate = nil; cover.stop() }
        for view in vlcCoverViews { view.removeFromSuperview() }
        vlcCoverPlayers.removeAll(); vlcCoverViews.removeAll()
        vlcSourceURL = nil; vlcPendingPosition = nil; vlcPauseAfterStart = false
        hlsDisplay = nil; hlsStatus = nil; hlsControl = nil
        if let observer = hlsTime { hls?.removeTimeObserver(observer) }
        for observer in [hlsEnd, hlsStall] { if let observer = observer { NotificationCenter.default.removeObserver(observer) } }
        hls?.pause(); hlsLayer?.removeFromSuperlayer()
        hls = nil; hlsTime = nil; hlsEnd = nil; hlsStall = nil; hlsLayer = nil
    }
    private func stopHLS() {
        mediaGeneration = UUID(); prepareTask?.cancel(); prepareTask = nil
        probeTask?.cancel(); probeTask = nil
        clearPlayer(); flvPlayback = nil; hlsRelay?.stop(); hlsRelay = nil; sourceLease = nil
        sourceURL = nil; savePlan = nil; mediaCommand = nil; lastFetchError = nil
        saveButton?.isHidden = true; pauseButton?.isHidden = true
        speedControl?.isHidden = true; timelineRow?.isHidden = true
        hasDisplayedVideo = false; pendingSeek = nil; initialPosition = nil; lastReportTime = nil; lastReportRunning = false
    }
    func remoteVolume(_ db: Float) { senderVolume = db <= -144 ? 0 : min(1, pow(10, db / 20)); audio.volume = volume * senderVolume; hls?.volume = audio.volume; vlcPlayer?.audio?.volume = Int32(volume * senderVolume * 100) }
    @objc private func changeVolume(_ control: NSSlider) { volume = control.floatValue; audio.volume = volume * senderVolume; hls?.volume = audio.volume; vlcPlayer?.audio?.volume = Int32(volume * senderVolume * 100); onLocalVolume?(volume) }
    @objc private func adjustPicture(_ button: NSButton) {
        picturePanel.changed = { [weak self] value in
            guard let self = self else { return }
            self.picture = value
            self.pictureContainer?.filters = value.filters()
            let transform = CATransform3DMakeScale(value.flipped ? -1 : 1, 1, 1)
            self.video.transform = transform
            self.hlsLayer?.transform = transform
            self.vlcView?.layer?.transform = transform
        }
        picturePanel.show(button)
    }
    func setLinearVolume(_ value: Float) { volume = max(0, min(1, value)); volumeSlider?.floatValue = volume; audio.volume = volume * senderVolume; hls?.volume = audio.volume }
    private func refreshSaveButton() {
        // Downloads are temporarily unavailable in the public UI.
        saveButton?.isHidden = true
    }
    @objc private func togglePause() { setRateHLS(!intendedPlaying) }
    @objc private func changeSpeed(_ sender: NSPopUpButton) { applyRateIndex(sender.indexOfSelectedItem) }
    private func applyRateIndex(_ index: Int) {
        selectedRate = Self.rates[index]
        speedControl?.selectItem(at: index)
        if intendedPlaying { hls?.rate = selectedRate; rampVLCRate(to: selectedRate) }; reportState()
    }
    // Keyboard speed control: step is nil to reset to 1x, otherwise move one
    // gear in the popup list. The choice persists in selectedRate until the
    // next media resets it, so one press keeps the new speed throughout.
    private func cycleRate(byKeyboard step: Int?) {
        guard !isLive, hls != nil || vlcPlayer != nil else { return }
        let current = Self.rates.firstIndex(of: selectedRate) ?? 1
        let next = step.map { min(max(current + $0, 0), Self.rates.count - 1) } ?? Self.rates.firstIndex(of: 1)!
        applyRateIndex(next)
        (window?.contentView as? PlayerSurface)?.showFeedback(L("播放速度") + " " + String(format: "%g×", selectedRate))
    }
    private func skipByKeyboard(_ delta: Double) {
        guard !isLive, hls != nil || vlcPlayer != nil else { return }
        skip(delta)
        (window?.contentView as? PlayerSurface)?.showFeedback(delta < 0 ? L("后退 10 秒") : L("前进 10 秒"))
    }
    @objc private func rewindTen() { skip(-10) }
    @objc private func forwardTen() { skip(10) }
    private var currentPositionSeconds: Double {
        if let player = vlcPlayer { return (player.time.value?.doubleValue ?? 0) / 1000 }
        return hls?.currentTime().seconds ?? 0
    }
    private func skip(_ delta: Double) { seekHLS(max(0, (pendingSeek ?? currentPositionSeconds) + delta)); reportState() }
    @objc private func showVolume() { volumeSlider?.isHidden.toggle() }
    @objc private func changePosition(_ sender: NSSlider) { seekHLS(sender.doubleValue); reportState() }
    @objc private func saveVideo() {
        guard let plan = savePlan, let window = window else { return }
        // Snapshot the item before opening the sheet; subsequent casts cannot retarget this download.
        let lease = sourceLease
        savePicker.choose(window: window, name: Self.saveFilename(mediaTitle)) { destination in
            guard let destination = destination else { return }
            DownloadManager.shared.start(plan: plan, destination: destination, lease: lease)
        }
    }
    static func saveFilename(_ title: String?) -> String {
        let cleaned = (title ?? "").components(separatedBy: CharacterSet(charactersIn: "/\\:\n\r\0")).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = cleaned.isEmpty ? L("AirScreen 视频") : String(cleaned.prefix(180))
        return name.lowercased().hasSuffix(".mp4") ? name : name + ".mp4"
    }
    @objc private func copyVideoURL() {
        guard let surface = window?.contentView as? PlayerSurface else { return }
        guard let url = sourceURL else { surface.showFeedback(L("当前没有可复制的视频链接")); return }
        clipboard.clearContents()
        let copied = clipboard.setString(url.absoluteString, forType: .string)
        surface.showFeedback(copied ? L("视频链接已复制") : L("复制失败，请重试"))
    }
    @objc private func togglePin(_ button: NSButton) {
        guard let window = window else { return }
        let pinned = window.level != .floating
        window.level = pinned ? .floating : .normal
        button.contentTintColor = pinned ? .systemBlue : .white
        button.state = pinned ? .on : .off
        button.toolTip = pinned ? L("取消置顶") : L("置顶播放器")
    }
    @objc private func fullScreen() { window?.toggleFullScreen(nil) }
    @objc private func stopSession() { disconnect() }

    private func present() {
        guard window == nil else { bringToFront(); return }
        let initialRect = ProcessInfo.processInfo.environment["AIRSCREEN_FULLSCREEN"] == "1"
            ? (NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 720, height: 405))
            : NSRect(x: 0, y: 0, width: 720, height: 405)
        let window = NSWindow(contentRect: initialRect,
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = title
        window.collectionBehavior = [.fullScreenPrimary, .managed, .moveToActiveSpace]
        window.isReleasedWhenClosed = false
        window.delegate = self
        let surface = PlayerSurface()
        surface.wantsLayer = true
        surface.layer?.backgroundColor = NSColor.black.cgColor
        let container = CALayer()
        container.addSublayer(video)
        surface.layer?.addSublayer(container)
        pictureContainer = container
        surface.display = container
        surface.contentLayer = video
        let audioLabel = NSTextField(labelWithString: L("正在接收音频"))
        audioLabel.textColor = .white
        audioLabel.font = .systemFont(ofSize: 20, weight: .medium)
        audioLabel.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(audioLabel)
        NSLayoutConstraint.activate([audioLabel.centerXAnchor.constraint(equalTo: surface.centerXAnchor),
                                     audioLabel.centerYAnchor.constraint(equalTo: surface.centerYAnchor)])
        self.audioLabel = audioLabel
        let save = NSButton(title: L("保存为 MP4…"), target: self, action: #selector(saveVideo))
        save.isHidden = true
        saveButton = save
        let pause = NSButton(title: L("暂停"), target: self, action: #selector(togglePause))
        pause.isHidden = true
        pauseButton = pause
        let slider = NSSlider(value: 1, minValue: 0, maxValue: 1, target: self, action: #selector(changeVolume(_:)))
        slider.setAccessibilityLabel(L("音量"))
        volumeSlider = slider
        slider.floatValue = volume
        let speed = NSPopUpButton(frame: .zero, pullsDown: false)
        speed.addItems(withTitles: ["0.75×", "1×", "1.25×", "1.5×", "2×"])
        speed.selectItem(at: 1); speed.target = self; speed.action = #selector(changeSpeed(_:))
        speed.setAccessibilityLabel(L("播放速度")); speed.isHidden = true; speedControl = speed
        let progress = PlaybackProgressSlider(value: 0, minValue: 0, maxValue: 1, target: self, action: #selector(changePosition(_:)))
        progress.setAccessibilityLabel(L("播放进度")); progress.isContinuous = true
        progressControl = progress
        func icon(_ symbol: String, _ title: String, _ action: Selector?) -> NSButton {
            let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: title)!, target: self, action: action)
            button.isBordered = false; button.contentTintColor = .white; button.toolTip = title
            button.setAccessibilityLabel(title)
            button.widthAnchor.constraint(equalToConstant: 36).isActive = true
            button.heightAnchor.constraint(equalToConstant: 32).isActive = true
            return button
        }
        pause.title = ""; pause.identifier = NSUserInterfaceItemIdentifier("player.pause")
        save.identifier = NSUserInterfaceItemIdentifier("player.save")
        pause.image = NSImage(systemSymbolName: "pause.fill", accessibilityDescription: L("暂停"))
        pause.imagePosition = .imageOnly; pause.isBordered = false; pause.contentTintColor = .white
        save.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: L("保存为 MP4"))
        save.imagePosition = .imageOnly; save.isBordered = false; save.contentTintColor = .white; save.toolTip = L("保存为 MP4…")
        slider.widthAnchor.constraint(equalToConstant: 90).isActive = true; slider.isHidden = true
        let spacer = NSView()
        let row = NSStackView(views: [pause, speed, icon("speaker.wave.2.fill", L("音量"), #selector(showVolume)), slider, icon("link", L("复制视频链接"), #selector(copyVideoURL)), save, spacer,
            icon("pin", L("置顶播放器"), #selector(togglePin(_:))),
            icon("slider.horizontal.3", L("画面"), #selector(adjustPicture(_:))), icon("arrow.up.left.and.arrow.down.right", L("全屏"), #selector(fullScreen))])
        row.spacing = 12
        let timeline = NSStackView(views: [progress.currentTimeLabel, progress, progress.totalTimeLabel])
        timeline.spacing = 10; timeline.isHidden = true; timelineRow = timeline
        progress.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let controls = NSStackView(views: [timeline, row])
        controls.orientation = .vertical; controls.alignment = .width; controls.spacing = 8
        controls.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        controls.wantsLayer = true; controls.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        controls.layer?.cornerRadius = 12
        surface.addSubview(controls); controls.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([controls.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 16),
            controls.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -16),
            controls.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -16)])
        let back = icon("gobackward.10", L("后退 10 秒"), #selector(rewindTen))
        let forward = icon("goforward.10", L("前进 10 秒"), #selector(forwardTen))
        let central = icon("pause.fill", L("播放或暂停"), #selector(togglePause)); centerPause = central
        let previous = icon("chevron.left", L("上一集：发送端未提供剧集队列"), nil)
        let next = icon("chevron.right", L("下一集：发送端未提供剧集队列"), nil)
        previous.isEnabled = false; next.isEnabled = false
        let middle = PlayerOverlay(buttons: [previous, back, central, forward, next])
        surface.addSubview(middle); middle.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([middle.centerYAnchor.constraint(equalTo: surface.centerYAnchor),
            middle.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            middle.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            middle.heightAnchor.constraint(equalToConstant: 100)])
        middle.isHidden = true; centerControls = middle; seekButtons = [back, forward]
        surface.controls = controls
        surface.middle = middle
        surface.largeButtons = [previous, back, central, forward, next]
        surface.togglePlayback = { [weak self] in if self?.hls != nil || self?.vlcPlayer != nil { self?.togglePause() } }
        surface.skipPlayback = { [weak self] delta in self?.skipByKeyboard(delta) }
        surface.changeRate = { [weak self] step in self?.cycleRate(byKeyboard: step) }
        window.contentView = surface
        window.contentMinSize = CGSize(width: 540, height: 300)
        window.center()
        self.window = window
        bringToFront()
        onWindowsChanged?()
    }

    private func bringToFront() {
        guard let window = window else { return }
        AppPresence.shared.show()
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    func close() {
        stopHLS()
        clock.rate = 0
        audio.flush()
        video.flushAndRemoveImage()
        if let window = window {
            window.delegate = nil
            window.close()
            self.window = nil
            onWindowsChanged?()
        }
    }
    func windowDidChangeScreen(_ notification: Notification) { onWindowsChanged?() }
    func windowDidMiniaturize(_ notification: Notification) { onWindowsChanged?() }
    func windowDidDeminiaturize(_ notification: Notification) { onWindowsChanged?() }
    func windowDidEnterFullScreen(_ notification: Notification) { onWindowsChanged?() }
    func windowDidExitFullScreen(_ notification: Notification) { onWindowsChanged?() }
    func windowShouldClose(_ sender: NSWindow) -> Bool { disconnect(); return false }
    private func removeVLCovers() {
        let views = vlcCoverViews + [vlcSnapshotCoverView].compactMap { $0 }
        guard !views.isEmpty || !vlcCoverPlayers.isEmpty else { return }
        let players = vlcCoverPlayers
        vlcCoverViews.removeAll(); vlcCoverPlayers.removeAll(); vlcSnapshotCoverView = nil
        for view in views { view.removeFromSuperview() }
        for player in players { player.delegate = nil; player.stop() }
    }
}

// MARK: - VLCKit delegate (direct-stream playback on the VLC engine)

extension Playback {
    func mediaPlayerStateChanged(_ notification: Notification) {
        guard let player = notification.object as? VLCMediaPlayer, player === vlcPlayer else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.vlcPlayer === player else { return }
            switch player.state {
            case .playing:
                self.hasDisplayedVideo = true; self.audioLabel?.isHidden = true
                if let fraction = self.vlcPendingPosition {
                    self.vlcPendingPosition = nil
                    player.position = fraction
                }
                if !self.vlcRamping { player.rate = self.isLive ? 1 : self.selectedRate }
                if self.vlcPauseAfterStart {
                    self.vlcPauseAfterStart = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self, weak player] in
                        guard let self = self, let player = player, self.vlcPlayer === player, !self.intendedPlaying else { return }
                        player.pause()
                        self.reportState()
                    }
                }
            case .ended:
                self.didReachEnd = true; self.intendedPlaying = false; self.mediaCommand?("eos")
                if self.senderStopped { self.onPlaybackEnded?() }
            case .error:
                self.failOrRetry(URLError(.cannotDecodeContentData), token: self.mediaGeneration, attempt: 2)
            default:
                break
            }
            self.reportState()
        }
    }
    func mediaPlayerSnapshot(_ notification: Notification) {
        guard let player = notification.object as? VLCMediaPlayer, player === vlcPlayer, let pending = vlcPendingRestart else { return }
        vlcPendingRestart = nil
        let image = player.lastSnapshot ?? NSImage(contentsOfFile: pending.path)
        DebugLog.shared.log("playback", "vlc-snapshot", ["haveImage": image != nil ? "true" : "false"])
        restartVLCPlayer(fraction: pending.fraction, target: pending.target, token: pending.token, snapshotImage: image)
    }
    func mediaPlayerTimeChanged(_ notification: Notification) {
        guard let player = notification.object as? VLCMediaPlayer, player === vlcPlayer else { return }
        // displayedPictures counts frames actually presented, unlike the
        // Playing state which only means the input started. Use it to time
        // the cover swap after a seek-restart.
        if (vlcSnapshotCoverView != nil || !vlcCoverViews.isEmpty), !vlcCoverRemovalScheduled,
           let media = player.media, media.statistics.displayedPictures > 0 {
            vlcCoverRemovalScheduled = true
            DispatchQueue.main.async { [weak self, weak player] in
                guard let self = self, let player = player, self.vlcPlayer === player else { return }
                self.removeVLCovers()
            }
        }
        if let last = lastReportTime, Date().timeIntervalSince(last) < 0.4 { return }
        DispatchQueue.main.async { [weak self] in self?.reportState() }
    }
}

final class PlayerSurface: NSView {
    weak var display: CALayer?
    weak var contentLayer: CALayer?
    weak var controls: NSStackView?
    weak var middle: PlayerOverlay?
    var largeButtons: [NSButton] = []
    var togglePlayback: (() -> Void)?
    var skipPlayback: ((Double) -> Void)?
    // Argument is the gear step, or nil to reset playback rate to 1x.
    var changeRate: ((Int?) -> Void)?
    private var idleTimer: Timer?
    private var monitor: Any?
    private var tracking: NSTrackingArea?
    private var feedbackTimer: Timer?
    private(set) var feedbackLabel: NSTextField?
    func showFeedback(_ message: String) {
        recordActivity()
        if feedbackLabel == nil {
            let label = NSTextField(wrappingLabelWithString: "")
            label.identifier = NSUserInterfaceItemIdentifier("player.feedback")
            label.alignment = .center; label.textColor = .white
            label.font = .systemFont(ofSize: 14, weight: .medium)
            label.drawsBackground = true; label.backgroundColor = NSColor.black.withAlphaComponent(0.85)
            label.wantsLayer = true; label.layer?.cornerRadius = 8
            addSubview(label); label.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([label.centerXAnchor.constraint(equalTo: centerXAnchor),
                label.topAnchor.constraint(equalTo: topAnchor, constant: 24),
                label.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -48)])
            feedbackLabel = label
        }
        feedbackTimer?.invalidate()
        feedbackLabel?.stringValue = "  " + message + "  "
        feedbackLabel?.isHidden = false
        if let label = feedbackLabel {
            NSAccessibility.post(element: label, notification: .announcementRequested,
                userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
        let timer = Timer(timeInterval: 2.5, repeats: false) { [weak self] _ in self?.feedbackLabel?.isHidden = true }
        feedbackTimer = timer; RunLoop.main.add(timer, forMode: .common)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor = monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        idleTimer?.invalidate()
        guard let window = window else { return }
        window.acceptsMouseMovedEvents = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .mouseMoved, .leftMouseDragged, .leftMouseDown, .scrollWheel]) { [weak self] event in
            guard let self = self, event.window === self.window else { return event }
            self.recordActivity()
            guard event.type == .keyDown, !event.isARepeat,
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                  self.window?.attachedSheet == nil, !(self.window?.firstResponder is NSTextView) else { return event }
            switch event.keyCode {
            case 49: self.togglePlayback?()       // Space: play/pause
            case 123: self.skipPlayback?(-10)     // Left arrow: back 10 seconds
            case 124: self.skipPlayback?(10)      // Right arrow: forward 10 seconds
            case 30: self.changeRate?(1)          // ]: one gear faster, kept until changed again
            case 33: self.changeRate?(-1)         // [: one gear slower
            case 24: self.changeRate?(nil)        // =: reset to 1x
            default: return event
            }
            return nil
        }
        recordActivity()
    }
    deinit { feedbackTimer?.invalidate(); idleTimer?.invalidate(); if let monitor = monitor { NSEvent.removeMonitor(monitor) } }
    func recordActivity() {
        controls?.alphaValue = 1; middle?.alphaValue = 1
        idleTimer?.invalidate()
        let timer = Timer(timeInterval: 5, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            if NSEvent.pressedMouseButtons != 0 || self.window?.attachedSheet != nil { self.recordActivity(); return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                self.controls?.animator().alphaValue = 0; self.middle?.animator().alphaValue = 0
            }
        }
        idleTimer = timer; RunLoop.main.add(timer, forMode: .common)
    }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        display?.frame = bounds
        contentLayer?.bounds = bounds
        contentLayer?.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
        middle?.needsLayout = true
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking = tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { recordActivity() }
    override func mouseMoved(with event: NSEvent) { recordActivity() }
}

// Keep periodic playback updates from changing the value under the pointer.
final class PlaybackProgressSlider: NSSlider {
    private(set) var isScrubbing = false
    let currentTimeLabel = NSTextField(labelWithString: "00:00")
    let totalTimeLabel = NSTextField(labelWithString: "--:--")
    private var timeLabelsConfigured = false
    static func timestamp(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "--:--" }
        let value = Int(seconds)
        if value >= 3600 { return String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) }
        return String(format: "%02d:%02d", value / 60, value % 60)
    }
    func updateTime(duration: Double) {
        if !timeLabelsConfigured {
            for label in [currentTimeLabel, totalTimeLabel] {
                label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
                label.textColor = .white
                label.setContentCompressionResistancePriority(.required, for: .horizontal)
                label.setContentHuggingPriority(.required, for: .horizontal)
            }
            currentTimeLabel.identifier = NSUserInterfaceItemIdentifier("player.currentTime")
            totalTimeLabel.identifier = NSUserInterfaceItemIdentifier("player.totalTime")
            timeLabelsConfigured = true
        }
        currentTimeLabel.stringValue = Self.timestamp(doubleValue)
        totalTimeLabel.stringValue = duration > 0 ? Self.timestamp(duration) : "--:--"
    }
    func beginScrubbing() { isScrubbing = true }
    func endScrubbing() { isScrubbing = false }
    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        currentTimeLabel.stringValue = Self.timestamp(doubleValue)
        // Continuous tracking updates the time immediately; seek only on release.
        if isScrubbing { return true }
        return super.sendAction(action, to: target)
    }
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        beginScrubbing()
        super.mouseDown(with: event)
        endScrubbing()
        _ = sendAction(action, to: target)
    }
}

// Explicit symmetric positions avoid unconstrained spacer widths moving Play off-center.
final class PlayerOverlay: NSView {
    let buttons: [NSButton]
    private var lastSize: CGFloat = 0
    init(buttons: [NSButton]) {
        self.buttons = buttons
        super.init(frame: .zero)
        for button in buttons {
            button.constraints.filter { $0.firstAttribute == .width || $0.firstAttribute == .height }.forEach { $0.isActive = false }
            button.translatesAutoresizingMaskIntoConstraints = true
            addSubview(button)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layout() {
        super.layout()
        let size = min(84, max(40, min(bounds.width / 12, (superview?.bounds.height ?? 300) / 6)))
        let edge = size / 2 + 16
        let centers = [edge, bounds.width / 6, bounds.midX, bounds.width * 5 / 6, bounds.width - edge]
        for (button, x) in zip(buttons, centers) {
            button.frame = NSRect(x: x - size / 2, y: bounds.midY - size / 2, width: size, height: size)
            if abs(size - lastSize) > 0.5 { button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: size * 0.68, weight: .medium) }
        }
        lastSize = size
    }
}
