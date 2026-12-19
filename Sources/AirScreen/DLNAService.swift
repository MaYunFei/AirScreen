import AppKit
import Foundation
import AirScreenCore

func xmlEscape(_ value: String) -> String {
    value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&apos;")
}
final class XMLFields: NSObject, XMLParserDelegate {
    var fields: [String: String] = [:]
    private var stack: [(String, String)] = []
    static func parse(_ data: Data) -> [String: String]? {
        guard !String(decoding: data, as: UTF8.self).uppercased().contains("<!DOCTYPE") else { return nil }
        let delegate = XMLFields(); let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true; parser.shouldResolveExternalEntities = false; parser.delegate = delegate
        return parser.parse() ? delegate.fields : nil
    }
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String]) { stack.append((elementName, "")) }
    func parser(_ parser: XMLParser, foundCharacters string: String) { if !stack.isEmpty { stack[stack.count-1].1 += string } }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) { if let item = stack.popLast() { fields[item.0] = item.1 } }
}

private final class GenaRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
final class DLNAService {
    private let http = DLNAHTTP()
    private let ssdp = SSDP()
    private let eventSession = URLSession(configuration: .ephemeral, delegate: GenaRedirects(), delegateQueue: nil)
    private var settings: ReceiverSettings
    private var playback: Playback?
    private var currentURL: URL?
    private var metadata = ""
    private var title = "DLNA"
    private var state = "NO_MEDIA_PRESENT"
    private var transportStatus = "OK"
    private var mediaContext = MediaHTTPContext()
    private var live = false
    private var speed: Float = 1
    private var duration = 0.0
    private var position = 0.0
    private var volume = 100
    private var muted = false
    private var generation = UUID()
    private var eventTimer: Timer?
    private var subscribers: [String: Subscription] = [:]
    var status = L("正在启动")
    var onError: ((String) -> Void)?
    var onWindowsChanged: (() -> Void)?
    var windows: [NSWindow] { [playback?.window].compactMap { $0 } }
    private let services = ["avt": "AVTransport", "rcs": "RenderingControl", "cmn": "ConnectionManager"]
    private let sink = "http-get:*:video/mp4:*,http-get:*:application/vnd.apple.mpegurl:*,http-get:*:application/x-mpegURL:*,http-get:*:video/x-flv:*"
    private struct Subscription {
        let path: String
        let callbacks: [URL]
        var expiry: Date
        var sequence: UInt32 = 0
        var busy = false
        var pending = false
    }
    init(settings: ReceiverSettings) { self.settings = settings }
    func start() {
        http.handler = { [weak self] request in self?.handle(request) ?? DLNAResponse(status: 503) }
        http.ready = { [weak self] port in
            guard let self = self else { return }
            do { try self.ssdp.start(port: port, identifier: self.settings.identifier); self.status = L("等待投放") }
            catch { self.status = error.localizedDescription }
            if ProcessInfo.processInfo.environment["AIRSCREEN_TRACE"] == "1" { FileHandle.standardError.write(Data("DLNA HTTP port \(port)\n".utf8)) }
        }
        http.failure = { [weak self] reason in self?.status = L("DLNA 启动失败：") + reason }
        ssdp.onFailure = http.failure
        do { try http.start() } catch { status = error.localizedDescription }
        eventTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.publish() }
    }
    func stop() { ssdp.stop(); http.stop(); eventTimer?.invalidate(); eventTimer = nil; stopPlayback(); subscribers.removeAll() }
    func configure(_ settings: ReceiverSettings) { self.settings = settings; ssdp.announce(alive: true) }
    private func stopPlayback() { generation = UUID(); playback?.close(); playback = nil; position = 0; state = currentURL == nil ? "NO_MEDIA_PRESENT" : "STOPPED"; publish() }
    private func play() {
        guard let url = currentURL else { return }
        if state == "STOPPED", playback != nil { stopPlayback() }
        if let existing = playback, existing.playerEngine != settings.playerEngine { stopPlayback() }
        if let playback = playback { _ = playback.setSpeed(speed); publish(); return }
        let token = UUID(); generation = token
        state = "TRANSITIONING"; transportStatus = "OK"
        let player = Playback(title: title, disconnect: { [weak self] in self?.stopPlayback() }, playerEngine: settings.playerEngine)
        playback = player
        player.mediaTitle = title == L("DLNA 视频") || title == "DLNA" ? nil : title
        player.onError = onError
        player.onWindowsChanged = onWindowsChanged
        player.onMediaError = { [weak self] _ in
            guard let self = self, self.generation == token else { return }
            self.transportStatus = "ERROR_OCCURRED"; self.state = "STOPPED"; self.publish()
        }
        player.onLocalVolume = { [weak self] value in self?.volume = Int(value * 100); self?.muted = false; self?.publish() }
        player.onState = { [weak self] value in
            guard let self = self, self.generation == token, self.state != "STOPPED" else { return }
            self.duration = value.duration; self.position = value.position; self.live = value.live
            if value.rate > 0 { self.speed = value.rate }
            self.state = value.status
        }
        player.setLinearVolume(muted ? 0 : Float(volume) / 100)
        player.playHLS(url, start: position, context: mediaContext) { [weak self] command in
            guard let self = self, self.generation == token else { return }
            if command == "eos" { self.state = "STOPPED"; self.publish() }
        }
        _ = player.setSpeed(speed)
        publish()
    }
    private func description() -> String {
        let list = services.sorted(by: { $0.key < $1.key }).map { key, name in
            "<service><serviceType>urn:schemas-upnp-org:service:\(name):1</serviceType><serviceId>urn:upnp-org:serviceId:\(name)</serviceId><SCPDURL>/scpd/\(key).xml</SCPDURL><controlURL>/ctl/\(key)</controlURL><eventSubURL>/evt/\(key)</eventSubURL></service>"
        }.joined()
        return "<?xml version=\"1.0\"?><root xmlns=\"urn:schemas-upnp-org:device-1-0\" xmlns:dlna=\"urn:schemas-dlna-org:device-1-0\"><specVersion><major>1</major><minor>0</minor></specVersion><device><deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType><friendlyName>\(xmlEscape(settings.name))</friendlyName><manufacturer>AirSreen</manufacturer><modelName>AirSreen</modelName><modelNumber>0.1</modelNumber><UDN>uuid:\(settings.identifier.lowercased())</UDN><dlna:X_DLNADOC>DMR-1.50</dlna:X_DLNADOC><serviceList>\(list)</serviceList></device></root>"
    }
    private func handle(_ request: DLNARequest) -> DLNAResponse {
        DebugLog.shared.log("dlna", request.method + " " + request.path, ["peer": request.peer, "soapAction": request.headers["soapaction"] ?? "", "body": String(decoding: request.body, as: UTF8.self)])
        if ["GET", "HEAD"].contains(request.method) {
            if ["/", "/description.xml"].contains(request.path) { return DLNAResponse(body: description()) }
            for key in services.keys where request.path == "/scpd/\(key).xml" {
                guard let path = Bundle.main.resourceURL?.appendingPathComponent("DLNA/\(key).xml"), let xml = try? String(contentsOf: path) else { return DLNAResponse(status: 404) }
                return DLNAResponse(body: xml)
            }
            return DLNAResponse(status: 404)
        }
        if ["SUBSCRIBE", "UNSUBSCRIBE"].contains(request.method) { return subscribe(request) }
        guard request.method == "POST", let key = request.path.split(separator: "/").last.map(String.init), let service = services[key], request.path == "/ctl/\(key)" else { return DLNAResponse(status: 404) }
        let urn = "urn:schemas-upnp-org:service:\(service):1"
        let soap = (request.headers["soapaction"] ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        guard soap.hasPrefix(urn + "#"), let action = soap.split(separator: "#").last.map(String.init), let args = XMLFields.parse(request.body), args[action] != nil else { return fault(402, "Invalid Args") }
        if key != "cmn", args["InstanceID"] != "0" { return fault(718, "Invalid InstanceID") }
        func ok(_ fields: [String: String] = [:]) -> DLNAResponse {
            let inner = fields.sorted(by: { $0.key < $1.key }).map { "<\($0.key)>\(xmlEscape($0.value))</\($0.key)>" }.joined()
            return DLNAResponse(body: envelope("<u:\(action)Response xmlns:u=\"\(urn)\">\(inner)</u:\(action)Response>"))
        }
        if key == "avt" {
            switch action {
            case "SetAVTransportURI":
                guard let raw = args["CurrentURI"] else { return fault(402, "Invalid Args") }
                var url: URL?
                if !raw.isEmpty {
                    mediaContext = MediaHTTPContext(senderHost: request.peer)
                    guard let parsed = try? mediaContext.resolve(MediaDownload.validURL(raw)) else { return fault(716, "Resource not found") }
                    url = parsed
                }
                stopPlayback(); currentURL = url; metadata = args["CurrentURIMetaData"] ?? ""
                title = XMLFields.parse(Data(metadata.utf8))?["title"] ?? L("DLNA 视频")
                duration = 0; position = 0; live = false; speed = 1
                state = url == nil ? "NO_MEDIA_PRESENT" : "STOPPED"
                // Match LeanCast: several mobile apps only send SetURI and then poll.
                play(); return ok()
            case "Play":
                guard currentURL != nil else { return fault(701, "Transition not available") }
                guard let requested = Float(args["Speed"] ?? ""), Playback.rates.contains(requested), !live || requested == 1 else { return fault(717, "Play speed not supported") }
                if requested != 1 { speed = requested }
                play(); return ok()
            case "Pause":
                guard playback != nil else { return fault(701, "Transition not available") }
                playback?.setRateHLS(false); state = "PAUSED_PLAYBACK"; publish(); return ok()
            case "Stop": stopPlayback(); return ok()
            case "Seek":
                guard ["REL_TIME", "ABS_TIME"].contains(args["Unit"] ?? "") else { return fault(710, "Seek mode not supported") }
                guard let seconds = Self.seconds(args["Target"] ?? ""), !live, duration > 0, seconds <= duration else { return fault(711, "Illegal seek target") }
                playback?.seekHLS(seconds); position = seconds; publish(); return ok()
            case "GetTransportInfo": return ok(["CurrentTransportState":state,"CurrentTransportStatus":transportStatus,"CurrentSpeed":String(speed)])
            case "GetPositionInfo": return ok(["Track":currentURL == nil ? "0":"1","TrackDuration":Self.time(duration),"TrackMetaData":metadata,"TrackURI":currentURL?.absoluteString ?? "","RelTime":Self.time(position),"AbsTime":Self.time(position),"RelCount":"-1","AbsCount":"-1"])
            case "GetMediaInfo": return ok(["NrTracks":currentURL == nil ? "0":"1","MediaDuration":Self.time(duration),"CurrentURI":currentURL?.absoluteString ?? "","CurrentURIMetaData":metadata,"NextURI":"","NextURIMetaData":"","PlayMedium":"NETWORK","RecordMedium":"NOT_IMPLEMENTED","WriteStatus":"NOT_IMPLEMENTED"])
            case "GetTransportSettings": return ok(["PlayMode":"NORMAL","RecQualityMode":"NOT_IMPLEMENTED"])
            case "GetDeviceCapabilities": return ok(["PlayMedia":"NETWORK","RecMedia":"NOT_IMPLEMENTED","RecQualityModes":"NOT_IMPLEMENTED"])
            case "GetCurrentTransportActions": return ok(["Actions":actions])
            default: return fault(401, "Invalid Action")
            }
        }
        if key == "rcs" {
            if let channel = args["Channel"], channel != "Master" { return fault(402, "Invalid Channel") }
            switch action {
            case "SetVolume":
                guard let value = Int(args["DesiredVolume"] ?? ""), (0...100).contains(value) else { return fault(402,"Invalid Args") }
                volume = value; playback?.setLinearVolume(muted ? 0 : Float(volume)/100); publish(); return ok()
            case "GetVolume": return ok(["CurrentVolume":"\(volume)"])
            case "SetMute":
                guard let value = args["DesiredMute"]?.lowercased(), ["0","1","false","true"].contains(value) else { return fault(402,"Invalid Args") }
                muted = ["1","true"].contains(value); playback?.setLinearVolume(muted ? 0 : Float(volume)/100); publish(); return ok()
            case "GetMute": return ok(["CurrentMute":muted ? "1":"0"])
            case "ListPresets": return ok(["CurrentPresetNameList":"FactoryDefaults"])
            case "SelectPreset":
                guard args["PresetName"] == "FactoryDefaults" else { return fault(701,"Invalid Name") }
                volume = 100; muted = false; playback?.setLinearVolume(1); publish(); return ok()
            case "GetVolumeDBRange": return ok(["MinValue":"-10240","MaxValue":"0"])
            default: return fault(401,"Invalid Action")
            }
        }
        switch action {
        case "GetProtocolInfo": return ok(["Source":"","Sink":sink])
        case "GetCurrentConnectionIDs": return ok(["ConnectionIDs":"0"])
        case "GetCurrentConnectionInfo":
            guard args["ConnectionID"] == "0" else { return fault(706,"Invalid connection reference") }
            return ok(["RcsID":"0","AVTransportID":"0","ProtocolInfo":"http-get:*:video/mp4:*","PeerConnectionManager":"","PeerConnectionID":"-1","Direction":"Input","Status":"OK"])
        default: return fault(401,"Invalid Action")
        }
    }
    private var actions: String {
        guard currentURL != nil else { return "" }
        let seek = !live && duration > 0 ? ",Seek" : ""
        switch state {
        case "PLAYING": return "Pause,Stop" + seek
        case "PAUSED_PLAYBACK": return "Play,Stop" + seek
        case "TRANSITIONING": return "Stop"
        case "STOPPED": return "Play" + seek
        default: return ""
        }
    }
    static func time(_ seconds: Double) -> String { let value = seconds.isFinite ? max(0, Int(seconds)) : 0; return String(format:"%02d:%02d:%02d",value/3600,(value/60)%60,value%60) }
    static func seconds(_ value: String) -> Double? {
        let parts = value.split(separator: ":").compactMap { Double($0) }
        guard parts.count == 3, parts.allSatisfy({ $0.isFinite && $0 >= 0 }), parts[1] < 60, parts[2] < 60 else { return nil }
        return parts[0]*3600 + parts[1]*60 + parts[2]
    }
    private func envelope(_ body: String) -> String { "<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body>\(body)</s:Body></s:Envelope>" }
    private func fault(_ code: Int, _ description: String) -> DLNAResponse {
        DLNAResponse(status: 500, body: envelope("<s:Fault><faultcode>s:Client</faultcode><faultstring>UPnPError</faultstring><detail><UPnPError xmlns=\"urn:schemas-upnp-org:control-1-0\"><errorCode>\(code)</errorCode><errorDescription>\(xmlEscape(description))</errorDescription></UPnPError></detail></s:Fault>"))
    }
    private func subscribe(_ request: DLNARequest) -> DLNAResponse {
        guard ["/evt/avt","/evt/rcs","/evt/cmn"].contains(request.path) else { return DLNAResponse(status:404) }
        subscribers = subscribers.filter { $0.value.expiry > Date() }
        let ttl = min(86400,max(60,Int((request.headers["timeout"] ?? "Second-1800").split(separator:"-").last ?? "1800") ?? 1800))
        if let sid = request.headers["sid"] {
            guard var sub = subscribers[sid], sub.path == request.path, request.headers["callback"] == nil, request.headers["nt"] == nil else { return DLNAResponse(status:412) }
            if request.method == "UNSUBSCRIBE" { subscribers.removeValue(forKey:sid); return DLNAResponse() }
            sub.expiry = Date().addingTimeInterval(Double(ttl)); subscribers[sid] = sub
            return DLNAResponse(headers:["SID":sid,"TIMEOUT":"Second-\(ttl)"])
        }
        guard request.method == "SUBSCRIBE", subscribers.count < 32, request.headers["nt"]?.lowercased() == "upnp:event",
              let raw = request.headers["callback"], !raw.unicodeScalars.contains(where: { $0.value < 32 }) else { return DLNAResponse(status:412) }
        let regex = try! NSRegularExpression(pattern: "<([^>]+)>")
        let callbacks = regex.matches(in: raw, range: NSRange(raw.startIndex..., in: raw)).compactMap { match -> URL? in
            guard let range = Range(match.range(at: 1), in: raw), let url = URL(string: String(raw[range])),
                  url.scheme?.lowercased() == "http", url.user == nil, url.password == nil,
                  url.host.map(MediaHTTPContext.host) == MediaHTTPContext.host(request.peer),
                  url.port == nil || (1...65535).contains(url.port!) else { return nil }
            return url
        }
        guard !callbacks.isEmpty else { return DLNAResponse(status:412) }
        let sid = "uuid:" + UUID().uuidString.lowercased()
        subscribers[sid] = Subscription(path:request.path,callbacks:Array(callbacks.prefix(4)),expiry:Date().addingTimeInterval(Double(ttl)))
        DispatchQueue.main.asyncAfter(deadline:.now()+0.1) { [weak self] in self?.notify(sid) }
        return DLNAResponse(headers:["SID":sid,"TIMEOUT":"Second-\(ttl)"])
    }
    private func publish() {
        subscribers = subscribers.filter { $0.value.expiry > Date() }
        for sid in subscribers.keys { notify(sid) }
    }
    private func eventBody(_ path: String) -> String {
        let property: String
        if path == "/evt/cmn" { property = "<e:property><SourceProtocolInfo></SourceProtocolInfo></e:property><e:property><SinkProtocolInfo>\(xmlEscape(sink))</SinkProtocolInfo></e:property><e:property><CurrentConnectionIDs>0</CurrentConnectionIDs></e:property>" }
        else {
            let fields: String
            let ns: String
            if path == "/evt/rcs" { ns = "RCS"; fields = "<Volume channel=\"Master\" val=\"\(volume)\"/><Mute channel=\"Master\" val=\"\(muted ? 1:0)\"/>" }
            else {
                ns = "AVT"
                fields = ["TransportState":state,"TransportStatus":transportStatus,"TransportPlaySpeed":String(speed),"CurrentTrackURI":currentURL?.absoluteString ?? "","AVTransportURI":currentURL?.absoluteString ?? "","CurrentTrackMetaData":metadata,"CurrentTrackDuration":Self.time(duration),"RelativeTimePosition":Self.time(position),"CurrentTransportActions":actions].sorted(by:{$0.key<$1.key}).map { "<\($0.key) val=\"\(xmlEscape($0.value))\"/>" }.joined()
            }
            property = "<e:property><LastChange>\(xmlEscape("<Event xmlns=\"urn:schemas-upnp-org:metadata-1-0/\(ns)/\"><InstanceID val=\"0\">\(fields)</InstanceID></Event>"))</LastChange></e:property>"
        }
        return "<?xml version=\"1.0\"?><e:propertyset xmlns:e=\"urn:schemas-upnp-org:event-1-0\">\(property)</e:propertyset>"
    }
    private func notify(_ sid: String) {
        guard var sub = subscribers[sid] else { return }
        if sub.busy { sub.pending = true; subscribers[sid] = sub; return }
        let body = Data(eventBody(sub.path).utf8)
        let headers = ["CONTENT-TYPE":"text/xml; charset=\"utf-8\"","NT":"upnp:event","NTS":"upnp:propchange","SID":sid,"SEQ":"\(sub.sequence)"]
        sub.sequence = sub.sequence == UInt32.max ? 1 : sub.sequence + 1; sub.busy = true; sub.pending = false; subscribers[sid] = sub
        let callbacks = sub.callbacks
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            var delivered = false
            for callback in callbacks {
                guard self.subscribers[sid] != nil else { return }
                var request = URLRequest(url: callback); request.httpMethod = "NOTIFY"; request.timeoutInterval = 5
                request.httpBody = body
                for (key,value) in headers { request.setValue(value,forHTTPHeaderField:key) }
                if let (_, response) = try? await self.eventSession.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200 { delivered = true; break }
            }
            guard var current = self.subscribers[sid] else { return }
            guard delivered else { self.subscribers.removeValue(forKey:sid); return }
            current.busy = false; self.subscribers[sid] = current
            if current.pending { self.notify(sid) }
        }
    }
}
