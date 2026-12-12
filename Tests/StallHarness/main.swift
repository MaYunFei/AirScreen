import AppKit
import AVFoundation
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
signal(SIGPIPE, SIG_IGN)
let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let values = try JSONSerialization.jsonObject(with: data) as! [String: Any]
let url = URL(string: values["CurrentURI"] as! String)!
let player = Playback(title: "AirSreen 停播诊断", disconnect: {})
var position = 0.0
player.onPlaybackState = { _, p, _ in position = p }
player.onMediaError = { fputs("Media error: \($0)\n", stderr) }
DispatchQueue.main.asyncAfter(deadline: .now()+0.5) {
Task { @MainActor in
 player.playHLS(url,start:0) { _ in }
 for _ in 0..<40 { try? await Task.sleep(nanoseconds: 500_000_000); if position > 1 { break } }
 print("Before seek",position); fflush(stdout)
 for target in [209.0, 300.0, 45.0] {
  player.seekHLS(target)
  for _ in 0..<20 { try? await Task.sleep(nanoseconds: 500_000_000); print("After seek",target,position); fflush(stdout) }
  guard position > target + 5 else { player.close(); exit(1) }
 }
 print("PASS real source forward/backward seeks continued without manual resume")
 player.close(); exit(0)
}
}
app.run()
