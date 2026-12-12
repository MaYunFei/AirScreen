import AppKit

final class DownloadManager: NSObject {
    static let shared = DownloadManager()
    private(set) var jobs: [DownloadJob] = []
    var whenIdle: (() -> Void)?
    var isBusy: Bool { jobs.contains { !$0.finished } }
    private var window: NSWindow?
    private let list = DownloadList()
    private var scrollView: NSScrollView?
    private let summary = NSTextField(labelWithString: "")
    private let empty = NSTextField(wrappingLabelWithString: L("视频播放窗口中可将支持的点播保存为 MP4。"))
    private let clear = NSButton(title: L("清除已结束"), target: nil, action: nil)
    private var rows: [UUID: DownloadRow] = [:]
    private var timer: Timer?

    @discardableResult func start(plan: SavePlan, destination: URL, lease: AnyObject?) -> DownloadJob? {
        guard !jobs.contains(where: { !$0.finished && $0.destination == destination }) else { show(); return nil }
        let job = DownloadJob(destination: destination, lease: lease)
        job.plan = plan
        job.onUpdate = { [weak self] in self?.refresh() }
        jobs.insert(job, at: 0)
        job.task = Task { @MainActor in
            do {
                guard let executable = Bundle.main.resourceURL?.appendingPathComponent("Engines/media-save") else { throw SaveFailure(L("缺少保存工具")) }
                try await MediaDownload.save(plan, to: destination, executable: executable, job: job)
                job.succeeded = true; job.status = L("已保存")
                DebugLog.shared.log("download", "completed", ["file": destination.lastPathComponent])
            } catch {
                DebugLog.shared.log("download", "failed", ["error": error.localizedDescription])
                job.status = job.isCancelled || Task.isCancelled ? L("已取消") : (error as? SaveFailure)?.message ?? L("下载失败，请检查网络、可用空间和媒体地址有效期。")
            }
            job.finished = true; job.lease = nil
            self.refresh()
            if !self.isBusy { self.whenIdle?(); self.whenIdle = nil }
        }
        show()
        return job
    }
    func cancelAll() { for job in jobs where !job.finished { job.cancel() } }
    func togglePause(_ job: DownloadJob) {
        guard !job.finished && !job.isCancelled else { return }
        if job.isPaused { job.resume() } else { job.pause() }
        refresh()
    }
    func removeRecord(_ job: DownloadJob) {
        guard job.finished else { return }
        jobs.removeAll { $0.id == job.id }; refresh()
    }
    func retry(_ job: DownloadJob) {
        guard job.finished, !job.succeeded, let plan = job.plan,
              !jobs.contains(where: { !$0.finished && $0.destination == job.destination }) else { return }
        removeRecord(job)
        start(plan: plan, destination: job.destination, lease: nil)
    }
    @objc private func clearFinished() { jobs.removeAll { $0.finished }; refresh() }
    @objc func show() {
        if window == nil {
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 480), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            panel.title = L("AirSreen 下载任务"); panel.isReleasedWhenClosed = false
            panel.contentMinSize = NSSize(width: 560, height: 320)
            let content = panel.contentView!
            let title = NSTextField(labelWithString: L("下载任务")); title.font = .systemFont(ofSize: 22, weight: .semibold)
            summary.font = .systemFont(ofSize: 12); summary.textColor = .secondaryLabelColor
            let heading = NSStackView(views: [title, summary]); heading.orientation = .vertical; heading.alignment = .leading
            clear.target = self; clear.action = #selector(clearFinished); clear.isBordered = false; clear.contentTintColor = .secondaryLabelColor
            clear.toolTip = L("仅移除记录，不删除文件")
            let header = NSStackView(views: [heading, NSView(), clear]); header.spacing = 16
            let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.drawsBackground = false
            list.orientation = .vertical; list.alignment = .leading; list.spacing = 12
            list.edgeInsets = NSEdgeInsets(top: 8, left: 20, bottom: 20, right: 20)
            list.translatesAutoresizingMaskIntoConstraints = true
            list.autoresizingMask = [.width]
            scroll.documentView = list
            scrollView = scroll
            for view in [header, scroll] { content.addSubview(view); view.translatesAutoresizingMaskIntoConstraints = false }
            NSLayoutConstraint.activate([
                header.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
                header.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
                header.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
                scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 16),
                scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor)])
            empty.textColor = .secondaryLabelColor; empty.alignment = .center
            content.layoutSubtreeIfNeeded()
            panel.center(); window = panel
            let timer = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in
                guard self?.window?.isVisible == true else { return }; self?.refresh()
            }
            self.timer = timer; RunLoop.main.add(timer, forMode: .common)
        }
        refresh(); AppPresence.shared.show()
        window?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
    func refresh() {
        guard window != nil else { return }
        let ids = Set(jobs.map(\.id))
        for id in Array(rows.keys) where !ids.contains(id) {
            if let row = rows.removeValue(forKey: id) { list.removeArrangedSubview(row); row.removeFromSuperview() }
        }
        if jobs.isEmpty {
            if empty.superview == nil { list.addArrangedSubview(empty); empty.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -40).isActive = true }
        } else if list.arrangedSubviews.contains(empty) { list.removeArrangedSubview(empty); empty.removeFromSuperview() }
        for (index, job) in jobs.enumerated() {
            let row: DownloadRow
            if let existing = rows[job.id] { row = existing }
            else {
                row = DownloadRow(job: job)
                row.primaryAction = { [weak self, weak job] in
                    guard let self = self, let job = job else { return }
                    if job.succeeded { NSWorkspace.shared.activateFileViewerSelecting([job.destination]) }
                    else if job.finished { self.retry(job) } else { self.togglePause(job) }
                }
                row.secondaryAction = { [weak self, weak job] in
                    guard let job = job else { return }; job.cancel(); self?.refresh()
                }
                row.removeAction = { [weak self, weak job] in if let job = job { self?.requestRemoval(job) } }
                rows[job.id] = row; list.insertArrangedSubview(row, at: index)
                row.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -40).isActive = true
            }
            row.update()
        }
        summary.stringValue = L("%@ 个任务 · %@ 个进行中", String(jobs.count), String(jobs.filter { !$0.finished }.count))
        clear.isEnabled = jobs.contains { $0.finished }
        if let scroll = scrollView {
            list.setFrameOrigin(.zero)
            list.setFrameSize(NSSize(width: scroll.contentView.bounds.width, height: list.frame.height))
            list.layoutSubtreeIfNeeded()
            list.setFrameSize(NSSize(width: scroll.contentView.bounds.width, height: list.fittingSize.height))
        }
    }
    private func requestRemoval(_ job: DownloadJob) {
        guard let window = window else { return }
        if !job.finished { return } // Cancel first; cleanup must finish before removal.
        guard job.succeeded, FileManager.default.fileExists(atPath: job.destination.path) else { removeRecord(job); return }
        let alert = NSAlert(); alert.messageText = L("移除下载任务")
        alert.informativeText = L("仅移除任务记录，还是将下载的文件移到废纸篓？") + "\n\n" + job.destination.path
        alert.addButton(withTitle: L("仅移除记录"))
        alert.addButton(withTitle: L("移到废纸篓"))
        alert.addButton(withTitle: L("取消"))
        alert.beginSheetModal(for: window) { [weak self, weak job] response in
            guard let self = self, let job = job else { return }
            if response == .alertFirstButtonReturn { self.removeRecord(job) }
            else if response == .alertSecondButtonReturn {
                do { try FileManager.default.trashItem(at: job.destination, resultingItemURL: nil); self.removeRecord(job) }
                catch {
                    let failure = NSAlert(); failure.messageText = L("无法移到废纸篓"); failure.informativeText = error.localizedDescription
                    failure.beginSheetModal(for: window)
                }
            }
        }
    }
}

private final class DownloadRow: NSView {
    let job: DownloadJob
    private let name = NSTextField(labelWithString: "")
    private let location = NSTextField(labelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let details = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator()
    private let primary = NSButton()
    private let secondary = NSButton()
    private let remove = NSButton()
    var primaryAction: (() -> Void)?
    var secondaryAction: (() -> Void)?
    var removeAction: (() -> Void)?
    init(job: DownloadJob) {
        self.job = job; super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("download." + job.id.uuidString)
        wantsLayer = true; layer?.cornerRadius = 12
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor; layer?.borderWidth = 0.5
        name.stringValue = job.destination.lastPathComponent; name.font = .systemFont(ofSize: 14, weight: .semibold)
        name.lineBreakMode = .byTruncatingMiddle; name.toolTip = job.destination.lastPathComponent
        location.stringValue = job.destination.deletingLastPathComponent().path
        location.lineBreakMode = .byTruncatingMiddle; location.font = .systemFont(ofSize: 11); location.textColor = .tertiaryLabelColor
        status.font = .systemFont(ofSize: 12); status.textColor = .secondaryLabelColor
        details.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular); details.textColor = .secondaryLabelColor
        progress.style = .bar; progress.minValue = 0; progress.maxValue = 1
        primary.target = self; primary.action = #selector(primaryClicked); primary.identifier = NSUserInterfaceItemIdentifier("download.primary")
        secondary.target = self; secondary.action = #selector(secondaryClicked); secondary.identifier = NSUserInterfaceItemIdentifier("download.cancel")
        remove.target = self; remove.action = #selector(removeClicked); remove.identifier = NSUserInterfaceItemIdentifier("download.remove")
        for button in [primary, secondary, remove] {
            button.title = ""; button.imagePosition = .imageOnly
            button.isBordered = false; button.contentTintColor = .secondaryLabelColor
            button.widthAnchor.constraint(equalToConstant: 30).isActive = true; button.heightAnchor.constraint(equalToConstant: 30).isActive = true
        }
        let top = NSStackView(views: [name, NSView(), primary, secondary, remove]); top.spacing = 8
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let stack = NSStackView(views: [top, location, progress, status, details]); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 7
        for label in [name, location, status, details] { label.alignment = .left }
        for view in [top, location, progress, status, details] { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        addSubview(stack); stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16), stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 14), stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14)])
        update()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    private func configure(_ button: NSButton, symbol: String, title: String) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        button.toolTip = title; button.setAccessibilityLabel(title)
    }
    func update() {
        let paused = job.isPaused, cancelled = job.isCancelled
        status.stringValue = job.finished ? job.status : (cancelled ? L("正在取消…") : (paused ? L("下载已暂停") : job.status))
        status.textColor = job.finished && !job.succeeded && !cancelled ? .systemRed : .secondaryLabelColor
        let snapshot = job.progress
        progress.isIndeterminate = !job.finished && !paused && snapshot.fraction == nil
        if progress.isIndeterminate { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
        progress.doubleValue = job.succeeded ? 1 : snapshot.fraction ?? 0
        let bytes = ByteCountFormatter.string(fromByteCount: snapshot.bytes, countStyle: .file)
        if let fraction = snapshot.fraction, !job.finished { details.stringValue = "\(Int(fraction * 100))% · \(bytes)" }
        else { details.stringValue = bytes }
        configure(primary, symbol: job.succeeded ? "folder" : (job.finished ? "arrow.clockwise" : (paused ? "play.fill" : "pause.fill")),
                  title: job.succeeded ? L("在 Finder 中显示") : (job.finished ? L("重试") : (paused ? L("继续下载") : L("暂停下载"))))
        primary.isEnabled = job.finished ? (job.succeeded || job.plan != nil) : !cancelled
        configure(secondary, symbol: "xmark.circle", title: L("取消")); secondary.isHidden = job.finished; secondary.isEnabled = !cancelled
        configure(remove, symbol: "trash", title: L("移除下载任务")); remove.isEnabled = job.finished
        remove.toolTip = job.finished ? L("移除下载任务") : L("请先取消下载，再移除记录")
    }
    @objc private func primaryClicked() { primaryAction?() }
    @objc private func secondaryClicked() { secondaryAction?() }
    @objc private func removeClicked() { removeAction?() }
}

private final class DownloadList: NSStackView { override var isFlipped: Bool { true } }
