import Foundation
import Network

// Immutable per-cast context; never take the sender address from media metadata.
struct MediaHTTPContext: Sendable {
    var senderHost: String?
    var trustedRoot: URL?
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
    static func host(_ value: String) -> String {
        var host = value.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if let zone = host.firstIndex(of: "%") { host = String(host[..<zone]) }
        if host.hasPrefix("::ffff:") { host = String(host.dropFirst(7)) }
        if let ip = IPv6Address(host) {
            let bytes = Array(ip.rawValue)
            if bytes.prefix(10).allSatisfy({ $0 == 0 }) && bytes[10] == 255 && bytes[11] == 255 {
                return bytes.suffix(4).map(String.init).joined(separator: ".")
            }
            return String(describing: ip)
        }
        return host
    }
    static func loopback(_ value: String) -> Bool {
        let value = host(value)
        if ["localhost", "0.0.0.0", "::", "::1", "0:0:0:0:0:0:0:1", "0:0:0:0:0:0:0:0"].contains(value) { return true }
        if let ip = IPv4Address(value) { return ip.rawValue.first == 127 }
        if let ip = IPv6Address(value) {
            let bytes = Array(ip.rawValue)
            return bytes.dropLast().allSatisfy { $0 == 0 } && bytes.last! <= 1 ||
                (bytes.prefix(10).allSatisfy { $0 == 0 } && bytes[10] == 255 && bytes[11] == 255 && (bytes[12] == 127 || bytes.suffix(4).allSatisfy { $0 == 0 }))
        }
        return false
    }
    func resolve(_ url: URL) throws -> URL {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { throw URLError(.badURL) }
        if let root = trustedRoot, scheme == root.scheme, Self.loopback(host),
           Self.loopback(root.host ?? ""), url.port == root.port { return url }
        guard Self.loopback(host), let peer = senderHost.map(Self.host), !Self.loopback(peer),
              IPv4Address(peer) != nil || IPv6Address(peer) != nil else { return url }
        // Replace only the authority host. URLComponents can normalize signed query bytes.
        let raw = url.absoluteString
        guard let authority = raw.range(of: "://") else { throw URLError(.badURL) }
        let start = authority.upperBound
        let end: String.Index
        if raw[start] == "[", let bracket = raw[start...].firstIndex(of: "]") { end = raw.index(after: bracket) }
        else { end = raw[start...].firstIndex(where: { ":/?#".contains($0) }) ?? raw.endIndex }
        var scopedPeer = peer
        if peer.hasPrefix("fe80:"), let senderHost = senderHost, let scope = senderHost.split(separator: "%").last,
           senderHost.contains("%"), scope.allSatisfy({ $0.isLetter || $0.isNumber }) { scopedPeer += "%25" + scope }
        let replacement = peer.contains(":") ? "[\(scopedPeer)]" : peer
        guard let result = URL(string: raw.replacingCharacters(in: start..<end, with: replacement)) else { throw URLError(.badURL) }
        return result
    }
    func request(_ url: URL) throws -> URLRequest {
        DebugLog.shared.log("network", "request", ["url": url.absoluteString])
        var request = URLRequest(url: try resolve(url), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        return request
    }
}

private final class MediaRedirects: NSObject, URLSessionTaskDelegate {
    let context: MediaHTTPContext
    init(_ context: MediaHTTPContext) { self.context = context }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, var redirect = try? context.request(url) else { completionHandler(nil); return }
        DebugLog.shared.log("network", "redirect", ["status": String(response.statusCode), "from": response.url?.absoluteString ?? "", "to": redirect.url?.absoluteString ?? ""])
        redirect.httpMethod = request.httpMethod
        if let range = request.value(forHTTPHeaderField: "Range") { redirect.setValue(range, forHTTPHeaderField: "Range") }
        completionHandler(redirect)
    }
}

final class MediaHTTP {
    let context: MediaHTTPContext
    let session: URLSession
    init(_ context: MediaHTTPContext = MediaHTTPContext()) {
        self.context = context
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 24 * 60 * 60
        session = URLSession(configuration: config, delegate: MediaRedirects(context), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }
    func prefix(_ url: URL, limit: Int = 65536) async throws -> (Data, URL) {
        var request = try context.request(url)
        request.setValue("bytes=0-\(limit - 1)", forHTTPHeaderField: "Range")
        let (stream, response) = try await session.bytes(for: request)
        defer { stream.task.cancel() }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw MediaHTTPError(status: (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        var result = Data()
        for try await byte in stream {
            try Task.checkCancellation()
            result.append(byte)
            if result.count >= limit { break }
        }
        return (result, response.url ?? url)
    }
}
struct MediaHTTPError: LocalizedError { let status: Int; var errorDescription: String? { MediaFailure.message(self) } }

enum MediaFailure {
    static func errors(_ error: Error) -> [NSError] {
        var result: [NSError] = [], next: NSError? = error as NSError
        while let current = next, result.count < 16 {
            result.append(current); next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return result
    }
    static func retryable(_ error: Error) -> Bool {
        errors(error).contains { ($0.domain == NSPOSIXErrorDomain && $0.code == 61) ||
            ($0.domain == NSURLErrorDomain && $0.code == NSURLErrorCannotConnectToHost) }
    }
    static func message(_ error: Error) -> String {
        if let http = error as? MediaHTTPError {
            if [401,403,410].contains(http.status) { return L("片源授权失效或地址已过期（HTTP %@），请重新投放", String(http.status)) }
            if http.status == 404 { return L("视频资源不存在（HTTP 404），请重新投放") }
            return L("片源服务器返回错误（HTTP %@）", String(http.status))
        }
        let codes = errors(error).map(\.code)
        if codes.contains(NSURLErrorTimedOut) { return L("连接片源超时，请检查网络后重新投放") }
        if codes.contains(NSURLErrorCannotFindHost) || codes.contains(NSURLErrorDNSLookupFailed) { return L("无法解析片源服务器地址") }
        if codes.contains(where: { (-1206 ... -1200).contains($0) }) { return L("片源的 HTTPS 连接或证书校验失败") }
        if retryable(error) { return L("片源服务器拒绝连接，请重新投放") }
        if codes.contains(NSURLErrorNetworkConnectionLost) || codes.contains(NSURLErrorNotConnectedToInternet) { return L("媒体连接中断，请检查网络") }
        return L("视频格式或编码暂不支持，或片源数据不完整")
    }
}
