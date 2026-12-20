import AppKit
import AVFoundation
import AirScreenCore

func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
struct UIFailure: Error { let message: String }
func require(_ value: Bool, _ message: String) throws { if !value { throw UIFailure(message: message) } }
func until(_ predicate: @escaping () -> Bool) async throws {
    for _ in 0..<150 { if predicate() { return }; try await Task.sleep(nanoseconds: 100_000_000) }
    throw UIFailure(message: "UI state did not converge")
}
setbuf(stdout, nil)
let application = NSApplication.shared
application.setActivationPolicy(.accessory)
signal(SIGPIPE, SIG_IGN)
let base = CommandLine.arguments[1]
let destination = URL(fileURLWithPath: CommandLine.arguments[2])
let player = Playback(title: "AirSreen 视频保存验证", disconnect: {})
final class TestSavePicker: VideoSavePicker {
    var completion: ((URL?) -> Void)?
    func choose(window: NSWindow, name: String, completion: @escaping (URL?) -> Void) {
        precondition(name.hasSuffix(".mp4"))
        self.completion = completion
    }
}
let picker = TestSavePicker()
player.savePicker = picker
player.clipboard = NSPasteboard.withUniqueName()
DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
Task { @MainActor in
    fputs("UI test started\n", stderr)
    do {
        var playing = false
        player.onPlaybackState = { _, _, state in playing = state }
        player.playHLS(URL(string: base + "/clip.mp4")!, start: 0) { _ in }
        let buttons = views(player.window!.contentView!).compactMap { $0 as? NSButton }
        try require(!buttons.contains(where: { $0.title.contains("录制") || $0.title.contains("直播") }), "removed features present")
        let save = buttons.first { $0.title == L("保存为 MP4…") }!
        let pause = buttons.first { $0.identifier?.rawValue == "player.pause" }!
        try await until { !save.isHidden && playing }
        fputs("UI media ready\n", stderr)
        if ProcessInfo.processInfo.environment["AIRSCREEN_TEST_TIMELINE_ONLY"] == "1" {
            let progress = views(player.window!.contentView!).compactMap { $0 as? PlaybackProgressSlider }.first!
            try require(progress.totalTimeLabel.stringValue == "01:30", "total time")
            try require(PlaybackProgressSlider.timestamp(3661) == "1:01:01", "hour format")
            try require(PlaybackProgressSlider.timestamp(.nan) == "--:--", "unknown time")
            progress.beginScrubbing(); progress.doubleValue = 40
            _ = progress.sendAction(progress.action, to: progress.target)
            try require(progress.currentTimeLabel.stringValue == "00:40", "immediate drag time")
            try await Task.sleep(nanoseconds: 1_200_000_000)
            try require(progress.doubleValue == 40 && progress.currentTimeLabel.stringValue == "00:40", "drag target overwritten")
            progress.endScrubbing(); _ = progress.sendAction(progress.action, to: progress.target)
            try await until { progress.doubleValue > 40.5 }
            try require(progress.currentTimeLabel.stringValue == PlaybackProgressSlider.timestamp(progress.doubleValue), "current time not advancing")
            for width: CGFloat in [540, 1200, 1920] {
                player.window!.setContentSize(NSSize(width: width, height: width * 0.6))
                let surface = player.window!.contentView!; surface.layoutSubtreeIfNeeded()
                let left = progress.currentTimeLabel.convert(progress.currentTimeLabel.bounds, to: surface)
                let bar = progress.convert(progress.bounds, to: surface)
                let right = progress.totalTimeLabel.convert(progress.totalTimeLabel.bounds, to: surface)
                try require(left.maxX <= bar.minX && bar.maxX <= right.minX && right.maxX < width, "timeline overlaps")
            }
            print("PASS current/total time, continuous drag preview, periodic update protection, released seek resumes and three timeline widths")
            player.close(); application.terminate(nil); return
        }

        try await until { application.isActive && player.window?.isKeyWindow == true }
        fputs("UI window active\n", stderr)
        let surface = player.window!.contentView as! PlayerSurface
        let pin = buttons.first { $0.toolTip == L("置顶播放器") }!
        pin.performClick(nil); try require(player.window!.level == .floating, "pin failed")
        pin.performClick(nil); try require(player.window!.level == .normal, "unpin failed")
        try require(application.activationPolicy() == .regular, "player missing from Dock")
        try require(pause.title.isEmpty, "bottom pause has overlapping title")
        surface.layoutSubtreeIfNeeded()
        let small = surface.largeButtons[2].frame.width
        player.window!.setContentSize(NSSize(width: 1200, height: 800)); surface.layoutSubtreeIfNeeded()
        try require(surface.largeButtons[2].frame.width > small, "center controls do not scale")
        for size in [NSSize(width: 540, height: 300), NSSize(width: 720, height: 405), NSSize(width: 1200, height: 800), NSSize(width: 1920, height: 1080)] {
            player.window!.setContentSize(size); surface.layoutSubtreeIfNeeded()
            let frames = surface.largeButtons.map { $0.convert($0.bounds, to: surface) }
            try require(abs(frames[2].midX - surface.bounds.midX) < 0.5 && abs(frames[2].midY - surface.bounds.midY) < 0.5, "play button not centered")
            try require(abs((frames[1].midX + frames[3].midX) / 2 - surface.bounds.midX) < 0.5, "seek buttons not symmetric")
            try require(abs(frames[0].minX - (surface.bounds.width - frames[4].maxX)) < 0.5, "episode buttons not symmetric")
            try require(frames.allSatisfy { abs($0.midY - surface.bounds.midY) < 0.5 }, "buttons not vertically aligned")
        }
        let copy = buttons.first { $0.toolTip == L("复制视频链接") }!
        copy.performClick(nil)
        try require(player.clipboard.string(forType: .string) == base + "/clip.mp4", "copied URL is incorrect")
        try require(surface.feedbackLabel?.isHidden == false && surface.feedbackLabel!.stringValue.contains(L("视频链接已复制")), "copy success feedback missing")
        try await Task.sleep(nanoseconds: 2_800_000_000)
        try require(surface.feedbackLabel?.isHidden == true, "copy feedback did not dismiss")
        player.clipboard.releaseGlobally()
        player.window!.setContentSize(NSSize(width: 1200, height: 800)); surface.layoutSubtreeIfNeeded()
        print("PASS copy URL and visible timed feedback; center and symmetry at four window sizes")
        surface.recordActivity()
        try await Task.sleep(nanoseconds: 5_500_000_000)
        try await until { surface.controls!.alphaValue == 0 && surface.middle!.alphaValue == 0 }
        surface.recordActivity()
        try require(surface.controls!.alphaValue == 1 && surface.middle!.alphaValue == 1, "controls did not reveal")
        try require(Playback.saveFilename("疾风劲草") == "疾风劲草.mp4", "media filename wrong")
        let space = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: player.window!.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)!
        application.postEvent(space, atStart: false)
        try await until { !playing }
        application.postEvent(space, atStart: false)
        try await until { playing }
        print("PASS Dock presence, pin, scalable controls, auto-hide, space shortcut and filename")
        var lastPosition = 0.0
        player.onPlaybackState = { _, position, isPlaying in playing = isPlaying; lastPosition = position }
        var keyboardRate: Float = 0
        player.onState = { keyboardRate = $0.rate }
        let keyboardWindowNumber = player.window!.windowNumber
        func keyEvent(_ code: UInt16) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: keyboardWindowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
        }
        let beforeSeek = lastPosition
        application.postEvent(keyEvent(124), atStart: false)
        try await until { lastPosition > beforeSeek + 5 }
        let afterForward = lastPosition
        application.postEvent(keyEvent(123), atStart: false)
        try await until { lastPosition < afterForward - 5 }
        application.postEvent(keyEvent(30), atStart: false)
        try await until { keyboardRate == 1.25 }
        application.postEvent(keyEvent(30), atStart: false)
        try await until { keyboardRate == 1.5 }
        application.postEvent(keyEvent(33), atStart: false)
        try await until { keyboardRate == 1.25 }
        application.postEvent(keyEvent(24), atStart: false)
        try await until { keyboardRate == 1 }
        print("PASS arrow seek and bracket/equal speed shortcuts")
        pause.performClick(nil)
        try await until { !playing }
        pause.performClick(nil)
        try await until { playing }
        fputs("UI pause/resume passed\n", stderr)
        let speed = views(player.window!.contentView!).compactMap { $0 as? NSPopUpButton }.first!
        speed.selectItem(at: 3); application.sendAction(speed.action!, to: speed.target, from: speed)
        var currentRate: Float = 0
        player.onState = { currentRate = $0.rate }
        pause.performClick(nil); pause.performClick(nil)
        try await until { currentRate == 1.5 }
        fputs("UI speed passed\n", stderr)
        player.window?.miniaturize(nil)
        player.setRateHLS(true)
        try await until { player.window?.isMiniaturized == false && player.window?.isKeyWindow == true }
        fputs("UI minimize/restore passed\n", stderr)
        let progress = views(player.window!.contentView!).compactMap { $0 as? PlaybackProgressSlider }.first!
        try require(progress.totalTimeLabel.stringValue == "01:30", "total duration not displayed")
        try require(PlaybackProgressSlider.timestamp(3661) == "1:01:01", "hour formatting")
        progress.beginScrubbing(); progress.doubleValue = 4
        _ = progress.sendAction(progress.action, to: progress.target)
        try require(progress.currentTimeLabel.stringValue == "00:04", "drag time not displayed immediately")
        try await Task.sleep(nanoseconds: 1_200_000_000)
        try require(progress.doubleValue == 4, "periodic update replaced the pointer's seek target")
        try require(progress.currentTimeLabel.stringValue == "00:04", "periodic update replaced drag time")
        progress.endScrubbing()
        _ = progress.sendAction(progress.action, to: progress.target)
        try await until { progress.doubleValue > 4.5 }
        print("PASS drag target survives periodic updates and released seek advances")
        fputs("UI playback ready\n", stderr)
        save.performClick(nil)
        try require(picker.completion != nil, "save destination picker was not requested")
        // Changing the active video while destination selection is pending must preserve the selected item.
        player.playHLS(URL(string: base + "/other.mp4")!, start: 0) { _ in }
        fputs("UI starting download\n", stderr)
        picker.completion?(destination)
        fputs("UI download start returned\n", stderr)
        picker.completion = nil
        try await until { FileManager.default.fileExists(atPath: destination.path) && !DownloadManager.shared.isBusy }
        print("PASS playback controls, save action with injected destination, independent download after video change")
        player.playHLS(URL(string: base + "/live.m3u8")!, start: 0) { _ in }
        try await Task.sleep(nanoseconds: 2_000_000_000)
        try require(save.isHidden, "live exposes save button")
        try require(!speed.isEnabled, "live allows local speed change")
        let managerWindow = application.windows.first { $0.title == L("AirSreen 下载任务") }
        try require(managerWindow != nil, "download manager missing")
        let labels = views(managerWindow!.contentView!).compactMap { $0 as? NSTextField }.map(\.stringValue)
        try require(labels.contains(L("已保存")), "download result not shown")
        print("PASS live save hidden, completed task visible")
        // Exercise queued proxy requests while repeatedly replacing the player.
        for index in 0..<16 {
            player.playHLS(URL(string: base + (index % 2 == 0 ? "/clip.mp4" : "/other.mp4"))!, start: 0) { _ in }
            try await Task.sleep(nanoseconds: 180_000_000)
        }
        player.close()
        try await Task.sleep(nanoseconds: 500_000_000)
        print("PASS rapid source replacement and shutdown with pending media requests")
        let manager = DownloadManager.shared
        let savedJob = manager.jobs.first { $0.succeeded && $0.destination == destination }!
        @MainActor func jobButton(_ job: DownloadJob, _ identifier: String) -> NSButton {
            let row = views(managerWindow!.contentView!).first { $0.identifier?.rawValue == "download." + job.id.uuidString }!
            return views(row).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == identifier }!
        }
        jobButton(savedJob, "download.remove").performClick(nil)
        try await until { managerWindow?.attachedSheet != nil }
        let confirmation = managerWindow!.attachedSheet!
        let choices = views(confirmation.contentView!).compactMap { $0 as? NSButton }.map(\.title)
        try require(choices.contains(L("仅移除记录")) && choices.contains(L("移到废纸篓")), "record/file removal choices missing")
        application.endSheet(confirmation, returnCode: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue)
        try await until { !manager.jobs.contains { $0.id == savedJob.id } }
        try require(FileManager.default.fileExists(atPath: destination.path), "record removal deleted the file")
        let plan = try await MediaDownload.inspect(URL(string: base + "/clip.mp4")!)
        let resumeDestination = destination.deletingLastPathComponent().appendingPathComponent("resumed.mp4")
        let pausedJob = manager.start(plan: plan, destination: resumeDestination, lease: nil)!
        manager.togglePause(pausedJob)
        try require(pausedJob.isPaused && jobButton(pausedJob, "download.primary").toolTip == L("继续下载"), "paused row not updated")
        try await Task.sleep(nanoseconds: 500_000_000)
        try require(!pausedJob.finished && !FileManager.default.fileExists(atPath: resumeDestination.path), "paused job finished")
        if let path = ProcessInfo.processInfo.environment["AIRSCREEN_UI_SNAPSHOT"], let view = managerWindow?.contentView {
            view.layoutSubtreeIfNeeded()
            let card = views(view).first { $0.identifier?.rawValue == "download." + pausedJob.id.uuidString }!
            let cardFrame = card.convert(card.bounds, to: view)
            try require(cardFrame.width > view.bounds.width - 80 && cardFrame.minX < 40, "download card does not fill the list width")
            try require(cardFrame.maxY > view.bounds.height / 2, "download card is not near the top")
            if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
        }
        jobButton(pausedJob, "download.primary").performClick(nil)
        try await until { pausedJob.finished }
        try require(pausedJob.succeeded, "resumed download failed")
        manager.removeRecord(pausedJob)
        let cancelDestination = destination.deletingLastPathComponent().appendingPathComponent("cancelled.mp4")
        let cancelJob = manager.start(plan: plan, destination: cancelDestination, lease: nil)!
        manager.togglePause(cancelJob)
        jobButton(cancelJob, "download.cancel").performClick(nil)
        try await until { cancelJob.finished }
        try require(!cancelJob.succeeded && !FileManager.default.fileExists(atPath: cancelDestination.path), "cancelled job saved a file")
        manager.removeRecord(cancelJob)
        let failedJob = manager.start(plan: SavePlan(direct: URL(string: base + "/missing.mp4")!), destination: cancelDestination, lease: nil)!
        try await until { failedJob.finished }
        try require(!failedJob.succeeded && jobButton(failedJob, "download.primary").toolTip == L("重试"), "retry missing")
        jobButton(failedJob, "download.primary").performClick(nil)
        try await until { manager.jobs.first?.id != failedJob.id && manager.jobs.first?.finished == true }
        manager.removeRecord(manager.jobs.first!)
        print("PASS download cards: pause/resume, cancel, retry, explicit file-removal confirmation and record-only deletion")
        if CommandLine.arguments.contains("--preview") { try await Task.sleep(nanoseconds: 45_000_000_000) }
        player.close(); exit(0)
    } catch { fputs("FAIL \(error)\n", stderr); player.close(); DownloadManager.shared.cancelAll(); exit(1) }
}
}
application.run()
