import Foundation

// Playback-only rolling cache. Never an export/recording; deleted with the cast.
final class FLVPlayback {
    private let process = Process()
    private let folder: URL
    private let relay: HLSPlaylistRelay
    private var stopped = false
    init(relay: HLSPlaylistRelay) throws {
        self.relay = relay
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("airsreen-flv-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    func start(_ source: URL) async throws -> URL {
        guard let executable = Bundle.main.resourceURL?.appendingPathComponent("Engines/media-save"),
              let local = relay.serve(folder: folder) else { throw URLError(.cannotCreateFile) }
        process.executableURL = executable
        process.arguments = ["-nostdin", "-hide_banner", "-loglevel", "error", "-y", "-rw_timeout", "8000000",
            "-i", source.absoluteString, "-map", "0:v:0", "-map", "0:a:0?", "-c:v", "copy", "-c:a", "aac",
            "-f", "hls", "-hls_time", "2", "-hls_list_size", "6", "-hls_delete_threshold", "2",
            "-hls_flags", "delete_segments+temp_file+omit_endlist", "-hls_segment_filename", folder.appendingPathComponent("segment-%08d.ts").path,
            folder.appendingPathComponent("index.m3u8").path]
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run()
        for _ in 0..<200 {
            try Task.checkCancellation()
            guard !stopped else { throw CancellationError() }
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent("index.m3u8").path) { return local }
            if !process.isRunning { throw URLError(.cannotDecodeContentData) }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw URLError(.timedOut)
    }
    func stop() {
        guard !stopped else { return }; stopped = true
        if process.isRunning {
            let folder = folder
            process.terminationHandler = { _ in try? FileManager.default.removeItem(at: folder) }
            process.terminate()
        } else { try? FileManager.default.removeItem(at: folder) }
    }
    deinit { stop() }
}
