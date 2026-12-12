import Foundation

// Rotating minute files keep the last 30 minutes across launches. All mutations
// and export snapshots share a queue, so exports cannot split an in-flight record.
final class DebugLog {
    static let shared = DebugLog()
    private let queue = DispatchQueue(label: "app.airscreen.debug")
    private var active: Bool
    private let directory: URL
    private let clock: () -> Date
    private var lastPrune: TimeInterval = 0
    init(directory: URL? = nil, enabled: Bool? = nil, clock: @escaping () -> Date = Date.init) {
        self.clock = clock
        active = enabled ?? UserDefaults.standard.bool(forKey: "debugEnabled")
        let environment = ProcessInfo.processInfo.environment
        self.directory = directory ?? environment["AIRSCREEN_DATA_DIRECTORY"].map { URL(fileURLWithPath: $0).appendingPathComponent("DebugLogs") }
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("AirSreen/DebugLogs")
    }
    var enabled: Bool { queue.sync { active } }
    func setEnabled(_ enabled: Bool) {
        queue.sync { active = enabled }
        UserDefaults.standard.set(enabled, forKey: "debugEnabled")
        if enabled {
            log("app", "debug enabled", ["version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "test",
                "system": ProcessInfo.processInfo.operatingSystemVersionString, "architecture": Self.architecture])
        }
    }
    private static var architecture: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }
    func log(_ category: String, _ message: String, _ fields: [String: String] = [:]) {
        queue.async {
            guard self.active else { return }
            let now = self.clock().timeIntervalSince1970
            do {
                try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                if now - self.lastPrune >= 60 { self.prune(now); self.lastPrune = now }
                let path = self.directory.appendingPathComponent("\(Int(now / 60)).jsonl")
                if !FileManager.default.fileExists(atPath: path.path) { FileManager.default.createFile(atPath: path.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
                var record: [String: Any] = ["timestamp": now, "category": category, "message": message]
                record["fields"] = fields
                var bytes = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
                bytes.append(10)
                let handle = try FileHandle(forWritingTo: path); defer { try? handle.close() }
                try handle.seekToEnd(); try handle.write(contentsOf: bytes)
            } catch { /* Diagnostics must never interrupt playback. */ }
        }
    }
    private func prune(_ now: TimeInterval) {
        for file in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] {
            if let minute = Double(file.deletingPathExtension().lastPathComponent), (minute + 1) * 60 < now - 1800 { try? FileManager.default.removeItem(at: file) }
        }
    }
    func export(to destination: URL) throws {
        try queue.sync {
            let now = clock().timeIntervalSince1970
            prune(now)
            var output = "AirScreen debug log — last 30 minutes\nExported: \(ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: now)))\n\n"
            let files = ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
            for file in files where file.pathExtension == "jsonl" {
                guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
                for line in text.split(separator: "\n") {
                    guard let value = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                          let time = value["timestamp"] as? Double, time >= now - 1800, time <= now else { continue }
                    output += String(line) + "\n"
                }
            }
            try output.write(to: destination, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
        }
    }
    func flush() { queue.sync {} }
}
