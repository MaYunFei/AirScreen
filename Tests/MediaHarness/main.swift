import AirScreenCore
import AudioToolbox
import AVFoundation
import MediaSamples

enum HarnessError: Error { case failed(String) }
func check(_ value: Bool, _ reason: String) throws {
    if !value { throw HarnessError.failed(reason) }
}
func testSettings() throws {
    let suite = UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    var before = ReceiverSettings.load(from: prefs, host: String(repeating: "房", count: 80))
    try check(before.name.utf8.count <= 50, "host truncation")
    let stableID = before.airPlayID
    before.name = try ReceiverSettings.validName("  测试会议室  ")
    before.pin = try ReceiverSettings.validPIN("0008")
    before.save(to: prefs)
    let after = ReceiverSettings.load(from: prefs, host: "changed")
    try check(after.name == "测试会议室" && after.pin == "0008" && after.airPlayID == stableID, "round-trip settings")
    for invalid in ["", "a\nb", "-n", String(repeating: "房", count: 17)] {
        try check((try? ReceiverSettings.validName(invalid)) == nil, "name validation")
    }
    try check((try? ReceiverSettings.validPIN("１２３４")) == nil, "PIN validation")
    for bytes in [[UInt8](repeating: 1, count: 15), [65,8,0,0,0xff,0xff,0xff,0xff,0,0,0,0,0,0,0,0]] {
        let pipe = Pipe(); try pipe.fileHandleForWriting.write(contentsOf: Data(bytes)); try pipe.fileHandleForWriting.close()
        do { _ = try FrameReader(pipe.fileHandleForReading).next(); throw HarnessError.failed("invalid frame accepted") }
        catch is FrameError {}
    }
}
func testMedia(_ input: URL, _ output: URL) throws {
    let handle = try FileHandle(forReadingFrom: input)
    defer { try? handle.close() }
    let reader = FrameReader(handle)
    let samples = ASMediaSamples()
    let audioOnly = CommandLine.arguments.last == "audio-only"
    var packets: [(Bool, CMSampleBuffer)] = []
    var origin: UInt64?
    while let frame = try reader.next() {
        let video = frame.kind == 86
        if origin == nil { origin = frame.timestamp }
        let time = CMTime(seconds: (Double(frame.timestamp) - Double(origin!)) / 1e9, preferredTimescale: 1_000_000)
        let sample = video ? samples.video(frame.data, at: time) : samples.audio(frame.data, codec: frame.format, at: time)
        guard let buffer = sample else { throw HarnessError.failed("sample creation") }
        packets.append((video, buffer))
    }
    // A temporary test container lets AVAssetReader decode exactly the compressed
    // samples produced by the shipping mirror pipeline. The product has no writer.
    let writer = try AVAssetWriter(outputURL: output, fileType: .mov)
    var inputs: [Bool: AVAssetWriterInput] = [:]
    for (video, buffer) in packets where inputs[video] == nil {
        let input = AVAssetWriterInput(mediaType: video ? .video : .audio, outputSettings: nil, sourceFormatHint: CMSampleBufferGetFormatDescription(buffer))
        writer.add(input); inputs[video] = input
    }
    try check(writer.startWriting(), "writer start")
    writer.startSession(atSourceTime: .zero)
    for (video, buffer) in packets {
        let input = inputs[video]!
        let deadline = Date().addingTimeInterval(5)
        while !input.isReadyForMoreMediaData && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        try check(input.isReadyForMoreMediaData && input.append(buffer), "test fixture append")
    }
    inputs.values.forEach { $0.markAsFinished() }
    let finished = DispatchSemaphore(value: 0)
    writer.finishWriting { finished.signal() }
    try check(finished.wait(timeout: .now() + 15) == .success && writer.status == .completed, "test fixture finish")
    let asset = AVURLAsset(url: output)
    let loaded = DispatchSemaphore(value: 0)
    asset.loadValuesAsynchronously(forKeys: ["tracks"]) { loaded.signal() }
    try check(loaded.wait(timeout: .now() + 10) == .success, "tracks timeout")
    var loadError: NSError?
    let trackStatus = asset.statusOfValue(forKey: "tracks", error: &loadError)
    try check(trackStatus == .loaded, "tracks: " + String(describing: loadError))
    if audioOnly { try check(asset.tracks(withMediaType: .video).isEmpty, "unexpected video in audio-only recording") }
    for type in (audioOnly ? [AVMediaType.audio] : [.audio, .video]) {
        guard let track = asset.tracks(withMediaType: type).first else { throw HarnessError.failed("missing media track") }
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = type == .audio ? [AVFormatIDKey: kAudioFormatLinearPCM] :
            [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        reader.add(output)
        let started = reader.startReading(); try check(started, "reader start " + type.rawValue + " " + String(describing: reader.error))
        var decoded = 0
        while let buffer = output.copyNextSampleBuffer() { decoded += CMSampleBufferGetNumSamples(buffer) }
        try check(reader.status == .completed && decoded >= (type == .audio ? 20000 : 20),
                  "decode " + type.rawValue + " " + String(decoded) + " " + (reader.error?.localizedDescription ?? ""))
        print("PASS recorded and decoded", type.rawValue, decoded, "samples")
    }
}
do {
    try testSettings()
    print("PASS Unicode name, PIN, stable identity and corrupt frame rejection")
    try testMedia(URL(fileURLWithPath: CommandLine.arguments[1]), URL(fileURLWithPath: CommandLine.arguments[2]))
} catch { fputs("FAIL: \(error)\n", stderr); exit(1) }
