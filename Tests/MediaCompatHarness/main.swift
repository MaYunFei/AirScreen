import Foundation
import Network

if CommandLine.arguments.count == 2 && CommandLine.arguments[1] == "--unit" {
    let context = MediaHTTPContext(senderHost: "[::ffff:192.0.2.10]")
    for host in ["localhost", "127.0.0.7", "0.0.0.0", "[::1]", "[::ffff:127.0.0.1]", "[0:0:0:0:0:0:0:1]"] {
        let suffix = ":7010/a%2fb.m3u8?sig=a%2Bb+c&empty=&repeat=1&repeat=2#fragment"
        let url = try context.resolve(URL(string: "http://" + host + suffix)!)
        precondition(url.absoluteString == "http://192.0.2.10" + suffix, url.absoluteString)
    }
    let original = URL(string: "http://media.example/path?sig=a%2Bb")!
    precondition((try? context.resolve(original)) == original)
    let internalRoot = URL(string: "http://127.0.0.1:7000/master.m3u8")!
    precondition((try? MediaHTTPContext(senderHost: "192.0.2.10", trustedRoot: internalRoot).resolve(internalRoot)) == internalRoot)
    precondition((try? context.resolve(URL(string: "file:///etc/passwd")!)) == nil)
    let request = try context.request(original)
    precondition(request.value(forHTTPHeaderField: "Accept") == "*/*")
    precondition(request.value(forHTTPHeaderField: "User-Agent")!.contains("Mozilla/5.0"))
    let header: [UInt8] = [70,76,86,1,0,0,0,0,9,0,0,0,0]
    func tag(_ kind: UInt8) -> [UInt8] { [kind,0,0,0,0,0,0,0,0,0,0,0,0,0,11] }
    var av = Data(header + tag(8) + tag(9)); FLVHeader.patch(&av); precondition(av[4] == 5)
    var video = Data(header + tag(9)); FLVHeader.patch(&video); precondition(video[4] == 1)
    var script = Data(header + tag(18)); FLVHeader.patch(&script); precondition(script[4] == 0)
    let wrapped = NSError(domain: NSURLErrorDomain, code: -1004, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: 61)])
    precondition(MediaFailure.retryable(wrapped)); precondition(!MediaFailure.retryable(MediaHTTPError(status: 403)))
    print("PASS peer IPv4/IPv6 rewrite, signed URL preservation, trusted AirPlay root, HTTP headers, FLV flag repair, error policy")
    exit(0)
}
guard CommandLine.arguments.count >= 2, let origin = URL(string: CommandLine.arguments[1]) else { exit(2) }
let context = MediaHTTPContext(senderHost: CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : nil)
let relay = try HLSPlaylistRelay(context: context)
relay.start(origin) { local in
    guard let local = local else { exit(3) }
    print(local.absoluteString); fflush(stdout)
}
dispatchMain()
