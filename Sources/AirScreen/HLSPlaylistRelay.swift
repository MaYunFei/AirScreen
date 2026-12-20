import Foundation
import Network

// A per-cast loopback proxy. Every manifest, segment, key and byte-range request
// uses the same headers, redirects and sender-host resolution as MP4 saving.
final class HLSPlaylistRelay {
    private let listener: NWListener
    private let http: MediaHTTP
    private struct Source { let url: URL; let playlist: Bool; var used: UInt64 }
    private var sources: [String: Source] = [:]
    private var paths: [URL: String] = [:]
    private var tick: UInt64 = 0
    // Per-cast in-memory caches. Seek restarts (notably the VLC engine, which
    // rebuilds its player) re-request the playlist and nearby segments;
    // without a cache every seek re-downloads them from the CDN, even ones
    // already played. Bounded so long streams cannot grow memory without limit.
    private var playlistCache: [URL: Data] = [:]
    private var segmentCache: [URL: (body: Data, type: String)] = [:]
    private var segmentCacheOrder: [URL] = []
    private var segmentCacheBytes = 0
    private static let segmentCacheLimit = 96 * 1024 * 1024
    private var clients: [ObjectIdentifier: NWConnection] = [:]
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var stopped = false
    private var readyCallback: ((URL?) -> Void)?
    private var localFolder: URL?
    private let localToken = UUID().uuidString
    var onPlaylist: ((Bool) -> Void)?
    var onFailure: ((Error) -> Void)?

    init(context: MediaHTTPContext = MediaHTTPContext()) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        http = MediaHTTP(context)
    }
    static func transportURL(_ url: URL) -> URL? { try? MediaHTTPContext().resolve(url) }
    func start(_ root: URL, playlist: Bool? = nil, ready: @escaping (URL?) -> Void) {
        readyCallback = ready
        listener.stateUpdateHandler = { [weak self] state in
            guard let self = self, !self.stopped, let callback = self.readyCallback else { return }
            switch state {
            case .ready:
                self.readyCallback = nil
                callback(self.mediaURL(root, playlist: playlist ?? root.absoluteString.lowercased().contains("m3u8")))
            case .failed: self.readyCallback = nil; callback(nil)
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self = self, !self.stopped, self.clients.count < 24 else { connection.cancel(); return }
            self.clients[ObjectIdentifier(connection)] = connection
            connection.stateUpdateHandler = { [weak self, weak connection] state in
                guard let connection = connection else { return }
                if case .failed = state { self?.finish(connection) }
            }
            connection.start(queue: .main)
            self.read(connection, Data())
        }
        listener.start(queue: .main)
    }
    func serve(folder: URL) -> URL? {
        guard let port = listener.port else { return nil }
        localFolder = folder
        return URL(string: "http://127.0.0.1:\(port.rawValue)/\(localToken)/index.m3u8")
    }
    deinit { stop() }
    func stop() {
        stopped = true
        let callback = readyCallback; readyCallback = nil; callback?(nil)
        listener.cancel()
        // Cancel the Swift tasks first. URLSession.bytes creates its native task
        // asynchronously; invalidating the session here races that creation.
        // MediaHTTP invalidates it after the last relay task has released self.
        tasks.values.forEach { $0.cancel() }
        clients.values.forEach { $0.cancel() }
        clients.removeAll(); tasks.removeAll()
    }
    private func mediaURL(_ origin: URL, playlist: Bool) -> URL? {
        guard let port = listener.port, let origin = try? http.context.resolve(origin) else { return nil }
        tick += 1
        let path: String
        if let existing = paths[origin] { path = existing; sources[path]?.used = tick }
        else {
            // Bound memory for long-running live streams, retaining recently used playlists.
            if paths.count >= 8192, let old = sources.min(by: { $0.value.used < $1.value.used }) {
                paths.removeValue(forKey: old.value.url); sources.removeValue(forKey: old.key)
            }
            let ext = playlist ? "m3u8" : (["mp4", "ts", "m4s", "aac", "flv"].contains(origin.pathExtension.lowercased()) ? origin.pathExtension.lowercased() : "bin")
            path = "/" + UUID().uuidString + "." + ext
            paths[origin] = path; sources[path] = Source(url: origin, playlist: playlist, used: tick)
        }
        return URL(string: "http://127.0.0.1:\(port.rawValue)\(path)")
    }
    private func read(_ client: NWConnection, _ bytes: Data) {
        client.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] part, _, end, error in
            guard let self = self, !self.stopped else { client.cancel(); return }
            var buffer = bytes
            if let part = part { buffer.append(part) }
            guard error == nil, buffer.count < 16384 else { self.finish(client); return }
            guard let boundary = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if end { self.finish(client) } else { self.read(client, buffer) }; return
            }
            let lines = String(decoding: buffer[..<boundary.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let fields = lines[0].split(separator: " ")
            guard fields.count == 3, ["GET", "HEAD"].contains(fields[0]) else { self.finish(client); return }
            let path = String(fields[1]), head = fields[0] == "HEAD"
            let range = lines.dropFirst().first(where: { $0.lowercased().hasPrefix("range:") }).map { String($0.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
            self.tasks[ObjectIdentifier(client)] = Task { @MainActor [weak self] in
                guard let self = self, !self.stopped, !Task.isCancelled else { return }
                defer { self.finish(client) }
                var headersSent = false
                do {
                    if let folder = self.localFolder, path.hasPrefix("/\(self.localToken)/") {
                        let name = String(path.dropFirst(self.localToken.count + 2))
                        guard !name.isEmpty, !name.contains("/"), !name.contains(".."), !name.contains("%"),
                              ["m3u8", "ts"].contains(URL(fileURLWithPath: name).pathExtension),
                              let body = try? Data(contentsOf: folder.appendingPathComponent(name)), body.count <= 32_000_000 else {
                            try await self.send(client, header: "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"); return
                        }
                        let type = name.hasSuffix("m3u8") ? "application/vnd.apple.mpegurl" : "video/mp2t"
                        try await self.send(client, header: "HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n")
                        if !head { try await self.send(client, body) }; return
                    }
                    guard let source = self.sources[path] else {
                        DebugLog.shared.log("relay", "unknown-path", ["path": path])
                        try await self.send(client, header: "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"); return
                    }
                    DebugLog.shared.log("relay", "request", ["path": path, "head": String(head), "playlist": String(source.playlist), "range": range ?? "", "url": source.url.absoluteString])
                    self.tick += 1; self.sources[path]?.used = self.tick
                    if head == false, let cached = source.playlist ? playlistCache[source.url] : nil {
                        DebugLog.shared.log("relay", "cache-hit", ["url": source.url.absoluteString, "playlist": "true"])
                        try await self.send(client, header: "HTTP/1.1 200 OK\r\nContent-Type: application/vnd.apple.mpegurl\r\nContent-Length: \(cached.count)\r\nConnection: close\r\n\r\n")
                        headersSent = true
                        try await self.send(client, cached); return
                    }
                    if head == false, range == nil, let cached = segmentCache[source.url] {
                        touchSegment(source.url)
                        DebugLog.shared.log("relay", "cache-hit", ["url": source.url.absoluteString, "playlist": "false"])
                        try await self.send(client, header: "HTTP/1.1 200 OK\r\nContent-Type: \(cached.type)\r\nContent-Length: \(cached.body.count)\r\nConnection: close\r\n\r\n")
                        headersSent = true
                        try await self.send(client, cached.body); return
                    }
                    var request = try self.http.context.request(source.url)
                    if head && !source.playlist { request.httpMethod = "HEAD" }
                    if !source.playlist, let range = range { request.setValue(range, forHTTPHeaderField: "Range") }
                    // Fast path: playlists and byte-range segment requests are finite
                    // bodies. Reading them via data(for:) avoids the per-byte
                    // AsyncBytes iteration below, which caps throughput far below
                    // video bitrates and starves AVPlayer. Truly open-ended streams
                    // (live FLV without a Range) keep the streaming path.
                    let relayStart = Date()
                    // Finite bodies only: playlists, segment files, and bounded
                    // Range requests. A whole-file Range over a large MP4 (or an
                    // open-ended live FLV) stays on the streaming path.
                    let rangeLength: Int? = range.flatMap { value in
                        let bounds = value.dropFirst("bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
                        guard bounds.count == 2, let start = Int(bounds[0]), let end = Int(bounds[1]), end >= start else { return nil }
                        return end - start + 1
                    }
                    let finiteExtension = ["ts", "m4s", "mp4", "mov", "m4v", "aac", "mp3"].contains(source.url.pathExtension.lowercased())
                    let buffered = source.playlist || ((finiteExtension || range != nil) && (rangeLength ?? 0) <= 64 * 1024 * 1024 && (range == nil || rangeLength != nil))
                    let response: HTTPURLResponse
                    var bufferedBody: Data?
                    var streamIterator: URLSession.AsyncBytes.AsyncIterator?
                    var streamTask: URLSessionDataTask?
                    if buffered {
                        let (data, resp) = try await self.http.session.data(for: request)
                        guard let resp = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                        response = resp; bufferedBody = data
                    } else {
                        let (stream, resp) = try await self.http.session.bytes(for: request)
                        streamTask = stream.task
                        guard let resp = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                        response = resp; streamIterator = stream.makeAsyncIterator()
                    }
                    defer { streamTask?.cancel() }
                    DebugLog.shared.log("relay", "response", ["url": source.url.absoluteString, "status": String(response.statusCode), "length": String(response.expectedContentLength), "range": range ?? "", "type": response.mimeType ?? ""])
                    guard (200..<300).contains(response.statusCode) else {
                        self.onFailure?(MediaHTTPError(status: response.statusCode))
                        var extra = ""
                        if let range = response.value(forHTTPHeaderField: "Content-Range") { extra = "Content-Range: \(range)\r\n" }
                        try await self.send(client, header: "HTTP/1.1 \(response.statusCode) Error\r\n\(extra)Content-Length: 0\r\nConnection: close\r\n\r\n"); return
                    }
                    if let body = bufferedBody {
                        let elapsed = Int(Date().timeIntervalSince(relayStart) * 1000)
                        if body.starts(with: Data("#EXTM3U".utf8)) {
                            guard body.count <= 2_000_000 else { throw URLError(.dataLengthExceedsMaximum) }
                            let text = String(decoding: body, as: UTF8.self)
                            if text.contains("#EXTINF:") { self.onPlaylist?(!text.contains("#EXT-X-ENDLIST")) }
                            let rewritten = Data(try self.rewrite(text, base: response.url ?? source.url).utf8)
                            // A VOD playlist never changes within a cast; caching it
                            // removes the largest single refetch on every seek restart.
                            if text.contains("#EXT-X-ENDLIST") { playlistCache[source.url] = rewritten }
                            try await self.send(client, header: "HTTP/1.1 200 OK\r\nContent-Type: application/vnd.apple.mpegurl\r\nContent-Length: \(rewritten.count)\r\nConnection: close\r\n\r\n")
                            headersSent = true
                            if !head { try await self.send(client, rewritten) }
                            DebugLog.shared.log("relay", "buffered-served", ["bytes": String(rewritten.count), "ms": String(elapsed), "playlist": "true"])
                            return
                        }
                        var served = body
                        if served.starts(with: Data([70, 76, 86, 1])) { FLVHeader.patch(&served) }
                        if range == nil, response.statusCode == 200 {
                            storeSegment(source.url, served, response.value(forHTTPHeaderField: "Content-Type") ?? "video/mp2t")
                        }
                        var header = "HTTP/1.1 \(response.statusCode) OK\r\nConnection: close\r\n"
                        for key in ["Content-Type", "Content-Length", "Content-Range", "Accept-Ranges"] {
                            if let value = response.value(forHTTPHeaderField: key) { header += "\(key): \(value)\r\n" }
                        }
                        if response.value(forHTTPHeaderField: "Content-Range") == nil, response.statusCode == 206,
                           let range, let eq = range.firstIndex(of: "="),
                           let dash = range[eq...].firstIndex(of: "-"),
                           let start = Int(range[range.index(after: eq)..<dash]),
                           let length = response.value(forHTTPHeaderField: "Content-Length").flatMap(Int.init), length > 0 {
                            let end = start + length - 1
                            let total = response.value(forHTTPHeaderField: "x-length") ?? String(start + length)
                            header += "Content-Range: bytes \(start)-\(end)/\(total)\r\n"
                        }
                        try await self.send(client, header: header + "\r\n"); headersSent = true
                        if !head { try await self.send(client, served) }
                        DebugLog.shared.log("relay", "buffered-served", ["bytes": String(served.count), "ms": String(elapsed), "playlist": "false"])
                        return
                    }
                    var iterator = streamIterator!, prefix = Data()
                    if !head || source.playlist {
                        prefix = try await Self.readChunk(&iterator, limit: 9)
                    }
                    if prefix.starts(with: Data("#EXTM3U".utf8)) {
                        var data = prefix
                        while true {
                            let chunk = try await Self.readChunk(&iterator, limit: 32768)
                            if chunk.isEmpty { break }; data.append(chunk)
                            if data.count > 2_000_000 { throw URLError(.dataLengthExceedsMaximum) }
                        }
                        let text = String(decoding: data, as: UTF8.self)
                        if text.contains("#EXTINF:") { self.onPlaylist?(!text.contains("#EXT-X-ENDLIST")) }
                        let body = Data(try self.rewrite(text, base: response.url ?? source.url).utf8)
                        DebugLog.shared.log("relay", "playlist-served", ["bytes": String(body.count), "head": String(head), "firstLines": String(decoding: body.prefix(300), as: UTF8.self)])
                        try await self.send(client, header: "HTTP/1.1 200 OK\r\nContent-Type: application/vnd.apple.mpegurl\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n")
                        headersSent = true
                        if !head { try await self.send(client, body) }; return
                    }
                    if prefix.starts(with: Data([70,76,86,1])) {
                        while prefix.count < 256 * 1024 && !FLVHeader.complete(prefix) {
                            let chunk = try await Self.readChunk(&iterator, limit: 4096)
                            if chunk.isEmpty { break }; prefix.append(chunk)
                        }
                        FLVHeader.patch(&prefix)
                    }
                    var header = "HTTP/1.1 \(response.statusCode) OK\r\nConnection: close\r\n"
                    for key in ["Content-Type", "Content-Length", "Content-Range", "Accept-Ranges"] {
                        if let value = response.value(forHTTPHeaderField: key) { header += "\(key): \(value)\r\n" }
                    }
                    // Some CDNs answer a Range request with 206 but no Content-Range;
                    // AVPlayer's byte-range HLS loader rejects such segments. Synthesize it.
                    if response.value(forHTTPHeaderField: "Content-Range") == nil, response.statusCode == 206,
                       let range, let eq = range.firstIndex(of: "="), range[range.index(after: eq)...].hasPrefix("bytes=") == false,
                       let dash = range[eq...].firstIndex(of: "-"),
                       let start = Int(range[range.index(after: eq)..<dash]),
                       let length = response.value(forHTTPHeaderField: "Content-Length").flatMap(Int.init), length > 0 {
                        let end = start + length - 1
                        let total = response.value(forHTTPHeaderField: "x-length") ?? String(start + length)
                        header += "Content-Range: bytes \(start)-\(end)/\(total)\r\n"
                    }
                    try await self.send(client, header: header + "\r\n"); headersSent = true
                    if head { return }
                    if !prefix.isEmpty { try await self.send(client, prefix) }
                    while true {
                        let chunk = try await Self.readChunk(&iterator, limit: 8192)
                        if chunk.isEmpty { break }
                        try await self.send(client, chunk)
                    }
                } catch {
                    if !Task.isCancelled && !self.stopped {
                        DebugLog.shared.log("relay", "failed", ["error": error.localizedDescription])
                        self.onFailure?(error)
                        if !headersSent { try? await self.send(client, header: "HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n") }
                    }
                }
            }
        }
    }
    private func storeSegment(_ url: URL, _ body: Data, _ type: String) {
        guard body.count <= 16 * 1024 * 1024 else { return }
        if let old = segmentCache[url] {
            segmentCacheBytes -= old.body.count
            segmentCacheOrder.removeAll { $0 == url }
        }
        segmentCache[url] = (body, type); segmentCacheBytes += body.count; segmentCacheOrder.append(url)
        while segmentCacheBytes > Self.segmentCacheLimit, let first = segmentCacheOrder.first {
            segmentCacheOrder.removeFirst()
            if let evicted = segmentCache.removeValue(forKey: first) { segmentCacheBytes -= evicted.body.count }
        }
    }
    private func touchSegment(_ url: URL) {
        segmentCacheOrder.removeAll { $0 == url }
        segmentCacheOrder.append(url)
    }
    // Consume AsyncBytes on the generic executor. Doing one await per byte
    // inside the main-actor connection task schedules an actor hop for every
    // byte, starving both decoding and the UI on large real-world segments.
    private static func readChunk(_ iterator: inout URLSession.AsyncBytes.AsyncIterator, limit: Int) async throws -> Data {
        var data = Data(); data.reserveCapacity(limit)
        for _ in 0..<limit {
            try Task.checkCancellation()
            guard let byte = try await iterator.next() else { break }
            data.append(byte)
        }
        return data
    }
    private func rewrite(_ manifest: String, base: URL) throws -> String {
        func address(_ raw: String, playlist: Bool) throws -> String {
            guard let resolved = URL(string: raw, relativeTo: base)?.absoluteURL else { throw URLError(.badURL) }
            if ["skd", "data"].contains(resolved.scheme?.lowercased() ?? "") { return raw }
            guard let local = mediaURL(resolved, playlist: playlist) else { throw URLError(.unsupportedURL) }
            return local.absoluteString
        }
        var nextIsVariant = false
        return try manifest.components(separatedBy: .newlines).map { raw -> String in
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("#") {
                // AVPlayer's playlist parser is stricter than GStreamer's: byte-range
                // playlists must declare version 4+, and EXTINF durations must be
                // decimal-floating-point. Normalize both instead of failing with -12642.
                if line.hasPrefix("#EXT-X-VERSION:") {
                    let declared = Int(line.dropFirst("#EXT-X-VERSION:".count)) ?? 3
                    return "#EXT-X-VERSION:\(max(declared, 4))"
                }
                if line.hasPrefix("#EXTINF:") {
                    let rest = line.dropFirst("#EXTINF:".count)
                    if let comma = rest.firstIndex(of: ",") {
                        let duration = rest[..<comma]
                        if !duration.contains("."), Double(duration) != nil {
                            return "#EXTINF:\(duration).000\(rest[comma...])"
                        }
                    }
                    return line
                }
                if line.hasPrefix("#EXT-X-STREAM-INF:") { nextIsVariant = true }
                let regex = try NSRegularExpression(pattern: #"URI="([^"]*)""#)
                var result = line
                for match in regex.matches(in: line, range: NSRange(line.startIndex..., in: line)).reversed() {
                    guard let range = Range(match.range(at: 1), in: result) else { continue }
                    let playlist = ["#EXT-X-MEDIA:", "#EXT-X-I-FRAME-STREAM-INF:", "#EXT-X-RENDITION-REPORT:"].contains(where: line.hasPrefix)
                    result.replaceSubrange(range, with: try address(String(result[range]), playlist: playlist))
                }
                return result
            }
            guard !line.isEmpty else { return line }
            defer { nextIsVariant = false }
            return try address(line, playlist: nextIsVariant)
        }.joined(separator: "\n")
    }
    private func send(_ client: NWConnection, header: String) async throws { try await send(client, Data(header.utf8)) }
    private func send(_ client: NWConnection, _ data: Data) async throws {
        try Task.checkCancellation()
        guard !stopped else { throw CancellationError() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            client.send(content: data, completion: .contentProcessed { error in
                if let error = error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }
    private func finish(_ client: NWConnection) {
        client.stateUpdateHandler = nil
        client.cancel()
        clients.removeValue(forKey: ObjectIdentifier(client))
        tasks.removeValue(forKey: ObjectIdentifier(client))?.cancel()
    }
}

// Some mobile FLV proxies omit audio/video flags. Infer only flags present in
// actual tags, with LeanCast's 32-tag / 256-KiB bounded lookahead.
enum FLVHeader {
    static func scan(_ data: Data) -> (UInt8, Bool) {
        guard data.count >= 9, data.starts(with: Data([70,76,86,1])) else { return (0, true) }
        let offset = data[5..<9].reduce(0) { ($0 << 8) | Int($1) }
        guard (9...1024).contains(offset) else { return (0, true) }
        var cursor = offset + 4, flags: UInt8 = 0, tags = 0
        while cursor + 11 <= data.count && tags < 32 {
            let type = data[cursor] & 31
            if type == 8 { flags |= 4 }; if type == 9 { flags |= 1 }
            if flags == 5 { return (flags, true) }
            let size = data[(cursor+1)..<(cursor+4)].reduce(0) { ($0 << 8) | Int($1) }
            cursor += 11 + size + 4; tags += 1
        }
        return (flags, tags >= 32 || data.count >= 256 * 1024)
    }
    static func complete(_ data: Data) -> Bool { scan(data).1 }
    static func patch(_ data: inout Data) { let flags = scan(data).0; if data.count >= 9 { data[4] |= flags } }
}
