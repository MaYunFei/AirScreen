import Foundation
import Network

struct DLNARequest {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data
    let peer: String
}
struct DLNAResponse {
    var status = 200
    var body = ""
    var headers: [String: String] = [:]
}
final class DLNAHTTP {
    private var listener: NWListener?
    private var clients: [UUID: NWConnection] = [:]
    var handler: ((DLNARequest) -> DLNAResponse)?
    var ready: ((UInt16) -> Void)?
    var failure: ((String) -> Void)?
    func start() throws {
        let listener = try NWListener(using: .tcp, on: .any)
        self.listener = listener
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            if case .ready = state, let port = listener?.port { self?.ready?(port.rawValue) }
            if case .failed(let error) = state { self?.failure?(error.localizedDescription) }
        }
        listener.newConnectionHandler = { [weak self] client in
            guard let self = self, self.clients.count < 32 else { client.cancel(); return }
            let id = UUID()
            self.clients[id] = client
            client.start(queue: .main)
            self.read(client, id: id, data: Data())
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.finish(id) }
        }
        listener.start(queue: .main)
    }
    func stop() { listener?.cancel(); listener = nil; for id in Array(clients.keys) { finish(id) } }
    private func finish(_ id: UUID) { clients.removeValue(forKey: id)?.cancel() }
    private func read(_ client: NWConnection, id: UUID, data: Data) {
        client.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] part, _, done, error in
            guard let self = self, self.clients[id] != nil else { return }
            var data = data
            if let part = part { data.append(part) }
            guard error == nil, data.count <= 1_100_000 else { self.finish(id); return }
            guard let boundary = data.range(of: Data("\r\n\r\n".utf8)) else {
                if done || data.count > 16384 { self.finish(id) } else { self.read(client, id: id, data: data) }; return
            }
            guard boundary.lowerBound <= 16384 else { self.finish(id); return }
            let lines = String(decoding: data[..<boundary.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let first = lines[0].split(separator: " ")
            guard first.count == 3 else { self.finish(id); return }
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { self.finish(id); return }
                let key = line[..<colon].lowercased()
                guard headers[key] == nil else { self.finish(id); return }
                headers[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            guard headers["transfer-encoding"] == nil, let length = Int(headers["content-length"] ?? "0"), length >= 0, length <= 1_048_576 else { self.finish(id); return }
            if data.count - boundary.upperBound < length {
                if done { self.finish(id) } else { self.read(client, id: id, data: data) }; return
            }
            var peer = ""
            if case .hostPort(let host, _) = client.endpoint { peer = "\(host)" }
            let request = DLNARequest(method: String(first[0]), path: String(first[1].split(separator: "?")[0]), headers: headers,
                body: data.subdata(in: boundary.upperBound..<(boundary.upperBound + length)), peer: peer)
            let response = self.handler?(request) ?? DLNAResponse(status: 503)
            let body = Data(response.body.utf8)
            let reason = [200:"OK",400:"Bad Request",404:"Not Found",405:"Method Not Allowed",412:"Precondition Failed",500:"Internal Server Error",503:"Service Unavailable"][response.status] ?? "Error"
            var head = "HTTP/1.1 \(response.status) \(reason)\r\nContent-Length: \(body.count)\r\nContent-Type: text/xml; charset=\"utf-8\"\r\nConnection: close\r\nEXT:\r\n"
            for (key, value) in response.headers { head += "\(key): \(value)\r\n" }
            var output = Data((head + "\r\n").utf8)
            if request.method != "HEAD" { output.append(body) }
            client.send(content: output, completion: .contentProcessed { [weak self] _ in self?.finish(id) })
        }
    }
}
