import AppKit
import AirScreenCore

private final class Worker {
    let process = Process()
    let input = Pipe()
    let output = Pipe()
    let errors = Pipe()
    var name = "AirPlay"
    var playback: Playback?
    var retiring = false
    var senderDB: Float = 0
    var senderHost: String?
    var port: Int?
    var engineStopped = false
    func control(_ text: String) {
        guard !engineStopped else { return }
        DebugLog.shared.log("airplay", "control", ["command": text]); try? input.fileHandleForWriting.write(contentsOf: Data((text + "\n").utf8))
    }
    func stopEngine() {
        guard !engineStopped else { return }
        try? input.fileHandleForWriting.write(contentsOf: Data("quit\n".utf8))
        engineStopped = true
        try? input.fileHandleForWriting.close()
    }
    func stop() {
        stopEngine()
        playback?.close()
        playback = nil
    }
}

final class AirPlayService {
    private var workers: [UUID: Worker] = [:]
    // Playbacks whose AirPlay sender has gone away but which keep playing
    // locally from their saved source URL. Keyed by the original worker id.
    private var detachedPlaybacks: [UUID: Playback] = [:]
    private var accepting: UUID?
    private var running = false
    private var failures = 0
    private var retry: DispatchWorkItem?
    var status = L("正在启动")
    private(set) var lastMediaError: String?
    var onWindowsChanged: (() -> Void)?
    var onError: ((String) -> Void)?
    var settings: ReceiverSettings
    var sessions: [(UUID, String)] { workers.compactMap { $0.value.playback != nil ? ($0.key, $0.value.name) : nil } + detachedPlaybacks.map { ($0.key, $0.value.mediaTitle ?? $0.value.window?.title ?? "AirPlay") } }
    var windows: [NSWindow] { workers.values.compactMap { $0.playback?.window } + detachedPlaybacks.values.compactMap { $0.window } }
    init(settings: ReceiverSettings) { self.settings = settings }

    func start() {
        running = true
        if accepting == nil { launch() }
    }
    func stop() {
        running = false
        retry?.cancel()
        for worker in workers.values { worker.stop() }
        workers.removeAll()
        for playback in detachedPlaybacks.values { playback.close() }
        detachedPlaybacks.removeAll()
        accepting = nil
    }
    func configure(_ new: ReceiverSettings) {
        guard settings != new else { return }
        settings = new
        if let id = accepting, let worker = workers[id] {
            retire(worker)
        } else if running { launch() }
    }
    func disconnect(_ id: UUID) {
        if let playback = detachedPlaybacks.removeValue(forKey: id) { playback.onPlaybackEnded = nil; playback.close(); return }
        workers[id]?.stop()
    }
    func show(_ id: UUID) { (workers[id]?.playback ?? detachedPlaybacks[id])?.window?.makeKeyAndOrderFront(nil) }
    // Debug/testing entry point (AIRSCREEN_AUTOPLAY_URL): play a direct HLS/MP4
    // URL locally without a sender, through the same relay + AVPlayer path.
    func playDirect(url: URL, title: String = "AirScreen Local Test") {
        let id = UUID()
        let playback = Playback(title: title, disconnect: { [weak self] in self?.disconnect(id) }, playerEngine: settings.playerEngine)
        playback.onError = onError
        playback.onWindowsChanged = onWindowsChanged
        playback.onMediaError = { [weak self] message in self?.lastMediaError = message }
        playback.onPlaybackEnded = { [weak self, weak playback] in
            guard let self = self, let playback = playback else { return }
            self.detachedPlaybacks.removeValue(forKey: id)
            playback.close()
        }
        detachedPlaybacks[id] = playback
        playback.playHLS(url, start: 0, fraction: false, context: MediaHTTPContext()) { _ in }
    }

    private func retire(_ worker: Worker) {
        guard !worker.retiring else { return }
        worker.retiring = true
        worker.control("withdraw")
    }
    private func update(_ value: String) { status = value }
    private func launch() {
        guard running, accepting == nil else { return }
        retry?.cancel()
        guard let bundle = Bundle.main.resourceURL else { return }
        let engine = bundle.appendingPathComponent("Engines/airplay-receiver")
        let worker = Worker()
        let id = UUID()
        do {
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let folder = ProcessInfo.processInfo.environment["AIRSCREEN_DATA_DIRECTORY"].map { URL(fileURLWithPath: $0) } ?? base.appendingPathComponent("AirSreen", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            worker.process.executableURL = engine
            worker.process.arguments = [settings.name, settings.airPlayID, folder.appendingPathComponent("airplay.pem").path]
            worker.process.environment = ["AIRSCREEN_PIN": settings.pin]
            worker.process.standardInput = worker.input
            worker.process.standardOutput = worker.output
            worker.process.environment?["AIRSCREEN_TRACE"] = "1"
            worker.process.standardError = worker.errors
            worker.errors.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil; return }
                DebugLog.shared.log("airplay-engine", String(decoding: data, as: UTF8.self))
                if ProcessInfo.processInfo.environment["AIRSCREEN_TRACE"] == "1" { FileHandle.standardError.write(data) }
            }
            try worker.process.run()
        } catch { update(L("启动失败 · ") + error.localizedDescription); return }
        accepting = id
        workers[id] = worker
        update(L("正在发布"))
        DispatchQueue.global(qos: .userInitiated).async { [weak self, worker] in
            do {
                let reader = FrameReader(worker.output.fileHandleForReading)
                while let frame = try reader.next() {
                    DispatchQueue.main.sync { self?.handle(frame, id: id) }
                }
            } catch { worker.control("quit") }
            worker.process.waitUntilExit()
            let code = worker.process.terminationStatus
            DispatchQueue.main.async { self?.ended(id, code: code) }
        }
    }

    private func handle(_ frame: ReceiverFrame, id: UUID) {
        guard let worker = workers[id] else { return }
        if ![65,86].contains(frame.kind) { DebugLog.shared.log("airplay", "frame", ["kind": String(frame.kind), "format": String(frame.format), "timestamp": String(frame.timestamp), "value": String(decoding: frame.data, as: UTF8.self)]) }
        switch frame.kind {
        case 82: // Ready after publishing both Bonjour services.
            worker.port = Int(String(decoding: frame.data, as: UTF8.self))
            failures = 0
            if accepting == id { update(L("等待投屏")) }
        case 80: worker.senderHost = String(decoding: frame.data, as: UTF8.self)
        case 78:
            worker.name = String(decoding: frame.data, as: UTF8.self)
            worker.playback?.setTitle(worker.name)
        case 76:
            worker.senderDB = Float(String(decoding: frame.data, as: UTF8.self)) ?? 0
            worker.playback?.remoteVolume(worker.senderDB)
        case 65, 86, 72, 85:
            var url: URL?
            if frame.kind == 72 || frame.kind == 85 {
                guard let parts = URLComponents(string: String(decoding: frame.data, as: UTF8.self)),
                      let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
                      let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
                      let mediaURL = parts.url else { return }
                if frame.kind == 72 {
                    guard scheme == "http", ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host),
                          parts.port == worker.port else { return }
                }
                url = mediaURL
            }
            if let existing = worker.playback, existing.playerEngine != settings.playerEngine {
                existing.close(); worker.playback = nil
            }
            if worker.playback == nil {
                let screen = Playback(title: worker.name, disconnect: { [weak self] in self?.disconnect(id) }, playerEngine: settings.playerEngine)
                screen.remoteVolume(worker.senderDB)
                screen.onError = onError
                screen.onMediaError = { [weak self] message in self?.lastMediaError = message }
                screen.onWindowsChanged = onWindowsChanged
                worker.playback = screen
                if accepting == id { retire(worker) }
            }
            if let url = url {
                lastMediaError = nil
                worker.playback?.playHLS(url, start: Double(frame.timestamp) / 1e9,
                                         fraction: frame.kind == 85 && frame.format == 1,
                                         context: MediaHTTPContext(senderHost: worker.senderHost, trustedRoot: frame.kind == 72 ? url : nil)) { [weak worker] command in worker?.control(command) }
            } else { worker.playback?.ingest(frame) }
        case 83: worker.playback?.seekHLS(Double(frame.timestamp) / 1e9)
        case 84:
            if frame.format == 0 { worker.playback?.setRateHLS(false) }
            else { _ = worker.playback?.setSpeed(frame.timestamp > 0 ? Float(Double(frame.timestamp) / 1e9) : 1) }
        case 87: // The previous name is withdrawn before publishing its replacement.
            if accepting == id { accepting = nil; launch() }
            if worker.playback == nil { worker.stop() }
        case 69: // 'E': sender teardown/reset, or the engine echoing our own eos.
            if let playback = worker.playback {
                if playback.didReachEnd || playback.endedByError || !playback.hasDirectSource {
                    worker.stop()
                } else if detachedPlaybacks[id] == nil {
                    // Sender stopped mid-stream: keep playing from the saved
                    // source. The relay and AVPlayer live in this process and
                    // do not need the AirPlay engine any more.
                    playback.senderDidStop()
                    playback.onPlaybackEnded = { [weak self, weak playback] in
                        guard let self = self, let playback = playback else { return }
                        self.detachedPlaybacks.removeValue(forKey: id)
                        playback.close()
                    }
                    detachedPlaybacks[id] = playback
                    worker.playback = nil
                    worker.stopEngine()
                    DebugLog.shared.log("airplay", "sender-stopped-keep-playing", ["id": id.uuidString])
                }
            }
        default: break
        }
    }
    private func ended(_ id: UUID, code: Int32) {
        guard let worker = workers.removeValue(forKey: id) else { return }
        worker.playback?.close()
        if accepting == id {
            accepting = nil
            failures += 1
            let message = code == 5 ? L("无法发布，请检查本地网络权限") : L("接收器已退出（%@）", String(code))
            update(message)
            if running {
                let work = DispatchWorkItem { [weak self] in self?.launch() }
                retry = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(min(30, 2 * failures)), execute: work)
            }
        }
    }
}
