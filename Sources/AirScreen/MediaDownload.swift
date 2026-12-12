import Foundation
import AVFoundation

struct SaveFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

// Immutable description of the item selected by the user, independent of playback state.
struct SavePlan {
    var direct: URL?
    var context = MediaHTTPContext()
    var playlists: [String: String] = [:]
    var root = "index.m3u8"
    var expectedDuration: Double?
}

enum MediaDownload {
    static func validURL(_ raw: String, base: URL? = nil) throws -> URL {
        guard let url = URL(string: raw, relativeTo: base)?.absoluteURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil, url.user == nil, url.password == nil else { throw SaveFailure(L("不支持的媒体地址")) }
        return url
    }
    static func fetch(_ url: URL, limit: Int, range: Bool = false, http: MediaHTTP) async throws -> (Data, URL) {
        var request = try http.context.request(url)
        if range { request.setValue("bytes=0-65535", forHTTPHeaderField: "Range") }
        let (stream, response) = try await http.session.bytes(for: request)
        defer { stream.task.cancel() }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), let base = response.url else {
            throw MediaHTTPError(status: (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        _ = try validURL(base.absoluteString)
        var bytes = Data()
        for try await byte in stream {
            try Task.checkCancellation()
            bytes.append(byte)
            if bytes.count >= limit {
                if range { break }
                throw SaveFailure(L("播放列表过大"))
            }
        }
        return (bytes, base)
    }
    static func attributes(_ line: String) -> [String: String] {
        let regex = try! NSRegularExpression(pattern: #"([A-Z0-9-]+)=("[^"]*"|[^,]*)"#)
        let source = line as NSString
        var result: [String: String] = [:]
        for match in regex.matches(in: line, range: NSRange(location: 0, length: source.length)) {
            result[source.substring(with: match.range(at: 1))] = source.substring(with: match.range(at: 2)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        return result
    }
    static func inspect(_ url: URL, context: MediaHTTPContext = MediaHTTPContext()) async throws -> SavePlan {
        let http = MediaHTTP(context)
        let (prefix, base) = try await fetch(url, limit: 65536, range: true, http: http)
        if prefix.count >= 12, String(data: prefix[4..<8], encoding: .ascii) == "ftyp" {
            return SavePlan(direct: base, context: context)
        }
        guard String(data: prefix.prefix(7), encoding: .utf8) == "#EXTM3U" else {
            throw SaveFailure(L("当前仅支持普通 MP4 和 HLS 点播保存"))
        }
        var plan = SavePlan(context: context)
        var visited = Set<URL>()
        func snapshot(_ url: URL, name: String, depth: Int) async throws {
            guard depth < 5, visited.insert(url).inserted else { throw SaveFailure(L("播放列表循环或嵌套过深")) }
            let (data, base) = try await fetch(url, limit: 2_000_000, http: http)
            guard let text = String(data: data, encoding: .utf8), text.hasPrefix("#EXTM3U") else { throw SaveFailure(L("无效的 HLS 播放列表")) }
            let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            for line in lines where line.hasPrefix("#EXT-X-SESSION-KEY:") {
                let values = attributes(line)
                guard values["METHOD"] == "AES-128", values["KEYFORMAT"] == nil || values["KEYFORMAT"] == "identity" else {
                    throw SaveFailure(L("受保护的视频不能导出普通 MP4"))
                }
            }
            if lines.contains(where: { $0.hasPrefix("#EXT-X-STREAM-INF:") }) {
                var variants: [(String, String)] = []
                for i in lines.indices where lines[i].hasPrefix("#EXT-X-STREAM-INF:") {
                    guard i + 1 < lines.count, !lines[i+1].hasPrefix("#"), !lines[i+1].isEmpty else { throw SaveFailure(L("缺少 HLS 清晰度地址")) }
                    variants.append((lines[i], lines[i+1]))
                }
                guard let selected = variants.max(by: { (Int(attributes($0.0)["BANDWIDTH"] ?? "0") ?? 0) < (Int(attributes($1.0)["BANDWIDTH"] ?? "0") ?? 0) }) else { throw SaveFailure(L("无可用的视频轨道")) }
                let videoName = "video-\(depth).m3u8"
                try await snapshot(validURL(selected.1, base: base), name: videoName, depth: depth + 1)
                var master = "#EXTM3U\n"
                var variant = selected.0
                if let group = attributes(variant)["AUDIO"] {
                    let tracks = lines.filter { $0.hasPrefix("#EXT-X-MEDIA:") && attributes($0)["TYPE"] == "AUDIO" && attributes($0)["GROUP-ID"] == group }
                    if let audio = tracks.first(where: { attributes($0)["DEFAULT"] == "YES" }) ?? tracks.first,
                       let uri = attributes(audio)["URI"] {
                        let audioName = "audio-\(depth).m3u8"
                        try await snapshot(validURL(uri, base: base), name: audioName, depth: depth + 1)
                        master += "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"sound\",NAME=\"Default\",DEFAULT=YES,AUTOSELECT=YES,URI=\"\(audioName)\"\n"
                        variant = variant.replacingOccurrences(of: "AUDIO=\"\(group)\"", with: "AUDIO=\"sound\"")
                    }
                }
                // Subtitles and alternate video groups are outside this MP4 audio/video export.
                variant = variant.replacingOccurrences(of: #",?(SUBTITLES|CLOSED-CAPTIONS|VIDEO)=("[^"]*"|[^,]*)"#, with: "", options: .regularExpression)
                plan.playlists[name] = master + variant + "\n" + videoName + "\n"
            } else {
                guard lines.contains("#EXT-X-ENDLIST"), lines.contains(where: { $0.hasPrefix("#EXTINF:") }) else { throw SaveFailure(L("直播不提供保存为 MP4")) }
                if !name.hasPrefix("audio-") {
                    plan.expectedDuration = lines.filter { $0.hasPrefix("#EXTINF:") }.reduce(0) { total, line in
                        total + (Double(line.dropFirst(8).split(separator: ",").first ?? "") ?? 0)
                    }
                }
                var output: [String] = []
                for line in lines {
                    if line.hasPrefix("#EXT-X-KEY:") {
                        let attr = attributes(line)
                        guard attr["METHOD"] == "NONE" || (attr["METHOD"] == "AES-128" && (attr["KEYFORMAT"] == nil || attr["KEYFORMAT"] == "identity")) else {
                            throw SaveFailure(L("受保护的视频不能导出普通 MP4"))
                        }
                    }
                    if line.isEmpty { continue }
                    if !line.hasPrefix("#") { output.append(try context.resolve(validURL(line, base: base)).absoluteString); continue }
                    if let start = line.range(of: "URI=\""), let end = line[start.upperBound...].firstIndex(of: "\"") {
                        let range = start.upperBound..<end
                        output.append(line.replacingCharacters(in: range, with: try context.resolve(validURL(String(line[range]), base: base)).absoluteString))
                    } else { output.append(line) }
                }
                plan.playlists[name] = output.joined(separator: "\n") + "\n"
            }
        }
        try await snapshot(base, name: plan.root, depth: 0)
        return plan
    }

    static func save(_ plan: SavePlan, to destination: URL, executable: URL, job: DownloadJob) async throws {
        let http = MediaHTTP(plan.context)
        let folder = destination.deletingLastPathComponent().appendingPathComponent(".airsreen-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("output.mp4")
        if let url = plan.direct {
            job.report(L("正在下载 MP4…"))
            let response = try await job.download(using: http.session, request: plan.context.request(url), to: output)
            try await job.checkpoint()
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw SaveFailure(L("下载失败，媒体地址可能已过期")) }
            let handle = try FileHandle(forReadingFrom: output)
            let head = try handle.read(upToCount: 12) ?? Data()
            try handle.close()
            guard head.count >= 8, String(data: head[4..<8], encoding: .ascii) == "ftyp" else { throw SaveFailure(L("服务器返回的不是 MP4 文件")) }
        } else {
            // Download every referenced object first. FFmpeg may skip an unavailable
            // remote segment; a missing object must fail the whole save instead.
            var resources: [URL: String] = [:]
            func local(_ raw: String) throws -> String {
                guard raw.hasPrefix("http://") || raw.hasPrefix("https://") else { return raw }
                let url = try validURL(raw)
                if let existing = resources[url] { return existing }
                let suffix = ["ts", "mp4", "m4s", "aac", "key"].contains(url.pathExtension.lowercased()) ? url.pathExtension.lowercased() : "bin"
                let name = "resource-\(resources.count).\(suffix)"
                resources[url] = name
                return name
            }
            for (name, text) in plan.playlists {
                let lines = try text.components(separatedBy: .newlines).map { line -> String in
                    if !line.hasPrefix("#") { return try local(line) }
                    if let start = line.range(of: "URI=\""), let end = line[start.upperBound...].firstIndex(of: "\"") {
                        let range = start.upperBound..<end
                        return line.replacingCharacters(in: range, with: try local(String(line[range])))
                    }
                    return line
                }
                try lines.joined(separator: "\n").write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }
            for (index, resource) in resources.sorted(by: { $0.value < $1.value }).enumerated() {
                try await job.checkpoint()
                job.setSegment(index, total: resources.count)
                job.report(L("正在下载分片 %@/%@…", String(index + 1), String(resources.count)))
                let response = try await job.download(using: http.session, request: plan.context.request(resource.key), to: folder.appendingPathComponent(resource.value))
                try await job.checkpoint()
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw SaveFailure(L("部分视频分片无法下载，未保存不完整视频。")) }
                job.setSegment(index + 1, total: resources.count)
            }
            job.report(L("正在封装 MP4…"))
            let process = Process()
            process.executableURL = executable
            process.arguments = ["-nostdin", "-hide_banner", "-loglevel", "error", "-y", "-protocol_whitelist", "file,crypto", "-allowed_extensions", "ALL", "-i", folder.appendingPathComponent(plan.root).path, "-map", "0:v:0", "-map", "0:a:0?", "-c", "copy", "-movflags", "+faststart", output.path]
            process.standardOutput = FileHandle.nullDevice
            let errors = Pipe()
            process.standardError = errors
            errors.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil; return }
                DebugLog.shared.log("download-engine", String(decoding: data, as: UTF8.self))
            }
            defer { errors.fileHandleForReading.readabilityHandler = nil }
            try await job.run(process)
        }
        try Task.checkCancellation()
        let asset = AVURLAsset(url: output)
        let protected = try await asset.load(.hasProtectedContent)
        let playable = try await asset.load(.isPlayable)
        guard !protected && playable else { throw SaveFailure(L("保存的媒体受保护或无法作为普通 MP4 播放。")) }
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite && duration > 0 else { throw SaveFailure(L("下载的视频没有有效时长。")) }
        if let expected = plan.expectedDuration, abs(duration - expected) > max(3, expected * 0.02) {
            DebugLog.shared.log("download", "duration mismatch", ["expected": String(expected), "actual": String(duration)])
            throw SaveFailure(L("下载的视频时长与片源不一致，未保存不完整视频。请导出 Debug 日志排查。"))
        }
        DebugLog.shared.log("download", "validated", ["duration": String(duration), "expected": String(plan.expectedDuration ?? duration)])
        try await job.checkpoint()
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: output)
        } else { try FileManager.default.moveItem(at: output, to: destination) }
    }
}

final class DownloadJob: @unchecked Sendable {
    let id = UUID()
    let destination: URL
    var status = L("正在检查点播源…")
    var finished = false
    var succeeded = false
    var onUpdate: (() -> Void)?
    var plan: SavePlan?
    var task: Task<Void, Never>?
    var lease: AnyObject?
    private let lock = NSLock()
    private var process: Process?
    private var transfer: URLSessionDownloadTask?
    private var cancelled = false
    private var paused = false
    private var waiters: [CheckedContinuation<Void, Error>] = []
    private var completedBytes: Int64 = 0
    private var segment: (Int, Int)?
    init(destination: URL, lease: AnyObject?) { self.destination = destination; self.lease = lease }
    var isPaused: Bool { lock.lock(); defer { lock.unlock() }; return paused }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    var progress: (fraction: Double?, bytes: Int64) {
        lock.lock(); defer { lock.unlock() }
        let received = transfer?.countOfBytesReceived ?? 0
        let expected = transfer?.countOfBytesExpectedToReceive ?? 0
        let current = expected > 0 ? min(1, Double(received) / Double(expected)) : 0
        let fraction: Double?
        if let (index, total) = segment { fraction = total > 0 ? min(0.95, (Double(index) + current) / Double(total) * 0.95) : nil }
        else { fraction = expected > 0 ? current * 0.95 : nil }
        return (fraction, completedBytes + received)
    }
    func setSegment(_ index: Int, total: Int) { lock.lock(); segment = (index, total); lock.unlock() }
    func report(_ text: String) { DispatchQueue.main.async { if !self.finished { self.status = text }; self.onUpdate?() } }
    func checkpoint() async throws {
        try Task.checkCancellation()
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if cancelled { lock.unlock(); continuation.resume(throwing: CancellationError()) }
                else if paused { waiters.append(continuation); lock.unlock() }
                else { lock.unlock(); continuation.resume() }
            }
        }, onCancel: { self.cancel() })
    }
    func pause() {
        lock.lock()
        guard !paused && !cancelled else { lock.unlock(); return }
        paused = true; transfer?.suspend()
        if let process = process, process.isRunning { _ = process.suspend() }
        lock.unlock()
    }
    func resume() {
        lock.lock()
        guard paused && !cancelled else { lock.unlock(); return }
        paused = false; transfer?.resume()
        if let process = process, process.isRunning { _ = process.resume() }
        let pending = waiters; waiters.removeAll(); lock.unlock()
        pending.forEach { $0.resume() }
    }
    func download(using session: URLSession, request: URLRequest, to destination: URL) async throws -> URLResponse {
        try await checkpoint()
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                guard !cancelled else { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
                let download = session.downloadTask(with: request) { [self] temporary, response, error in
                    var outcome: Result<URLResponse, Error>
                    var size: Int64 = 0
                    do {
                        if let error = error { throw error }
                        guard let temporary = temporary, let response = response else { throw URLError(.badServerResponse) }
                        // URLSession deletes its temporary file after this callback returns.
                        // Move it into the job's private working directory before resuming.
                        size = (try FileManager.default.attributesOfItem(atPath: temporary.path)[.size] as? NSNumber)?.int64Value ?? 0
                        try FileManager.default.moveItem(at: temporary, to: destination)
                        outcome = .success(response)
                    } catch { outcome = .failure(error) }
                    lock.lock(); transfer = nil; completedBytes += size; lock.unlock()
                    continuation.resume(with: outcome)
                }
                transfer = download
                if !paused { download.resume() }
                lock.unlock()
            }
        }, onCancel: { self.cancel() })
    }
    func run(_ child: Process) async throws {
        try await checkpoint()
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock(); defer { lock.unlock() }
                guard !cancelled else { continuation.resume(throwing: CancellationError()); return }
                process = child
                child.terminationHandler = { [self] child in
                    lock.lock(); process = nil; let wasCancelled = cancelled; lock.unlock()
                    if wasCancelled { continuation.resume(throwing: CancellationError()) }
                    else if child.terminationStatus == 0 { continuation.resume() }
                    else { continuation.resume(throwing: SaveFailure(L("保存未完成：片源已失效、轨道无法封装为 MP4，或任务已取消。"))) }
                }
                do { try child.run(); if paused { _ = child.suspend() } }
                catch { process = nil; child.terminationHandler = nil; continuation.resume(throwing: error) }
            }
        }, onCancel: { self.cancel() })
    }
    func cancel() {
        lock.lock()
        guard !cancelled else { lock.unlock(); return }
        cancelled = true
        transfer?.cancel()
        if let process = process, process.isRunning {
            if paused { _ = process.resume() }
            process.terminate()
        }
        let pending = waiters; waiters.removeAll(); lock.unlock()
        pending.forEach { $0.resume(throwing: CancellationError()) }
        task?.cancel()
    }
}
