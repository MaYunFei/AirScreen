// Run a loopback HLS relay on an isolated synthetic origin for the AVPlayer test.
import Foundation

guard CommandLine.arguments.count == 2, let origin = URL(string: CommandLine.arguments[1]) else { exit(2) }
let relay = try HLSPlaylistRelay()
relay.start(origin) { local in
    guard let local = local else { exit(3) }
    print(local.absoluteString)
    fflush(stdout)
}
dispatchMain()
