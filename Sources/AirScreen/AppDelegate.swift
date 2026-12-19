import AppKit
import ServiceManagement
import AirScreenCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private var receiver: AirPlayService!
    private var dlna: DLNAService!
    private var settingsWindow: NSWindow?
    private let name = NSTextField()
    private let pin = NSSecureTextField()
    private let login = NSButton(checkboxWithTitle: L("登录 Mac 时自动启动"), target: nil, action: nil)
    private let debug = NSButton(checkboxWithTitle: L("Debug 日志"), target: nil, action: nil)
    private let exportLogs = NSButton(title: L("导出日志…"), target: nil, action: nil)
    private let language = NSPopUpButton(frame: .zero, pullsDown: false)
    private let playerEngineMenu = NSPopUpButton(frame: .zero, pullsDown: false)
    private let languageNote = NSTextField(wrappingLabelWithString: L("语言将在重新打开 AirScreen 后生效，当前投屏不会中断。"))
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let layout = SessionLayout()
    private var layoutPending = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppPresence.shared.start()
        DebugLog.shared.log("app", "launch")
        let settings = ReceiverSettings.load(host: Host.current().localizedName ?? "Mac")
        receiver = AirPlayService(settings: settings)
        receiver.onError = { [weak self] message in self?.alert(message) }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "airplayvideo", accessibilityDescription: "AirSreen")
        item.button?.toolTip = "AirSreen · " + settings.name
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        dlna = DLNAService(settings: settings)
        dlna.onError = receiver.onError
        receiver.onWindowsChanged = { [weak self] in self?.scheduleLayout() }
        dlna.onWindowsChanged = receiver.onWindowsChanged
        receiver.start()
        dlna.start()
        if let auto = ProcessInfo.processInfo.environment["AIRSCREEN_AUTOPLAY_URL"], let url = URL(string: auto) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.receiver.playDirect(url: url) }
        }
        if !UserDefaults.standard.bool(forKey: "hasOpened") {
            showSettings()
            UserDefaults.standard.set(true, forKey: "hasOpened")
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let window = AppPresence.userWindows.first {
            AppPresence.shared.show()
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else { showSettings() }
        return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        DownloadManager.shared.cancelAll()
        receiver.stop()
        dlna.stop()
        if DownloadManager.shared.isBusy {
            DownloadManager.shared.whenIdle = { sender.reply(toApplicationShouldTerminate: true) }
            return .terminateLater
        }
        return .terminateNow
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: receiver.settings.name, action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "AirPlay · " + receiver.status, action: nil, keyEquivalent: "")
        if let message = receiver.lastMediaError {
            menu.addItem(withTitle: message, action: nil, keyEquivalent: "")
        }
        menu.addItem(withTitle: "DLNA · " + dlna.status, action: nil, keyEquivalent: "")
        let sessions = receiver.sessions
        let dlnaWindows = dlna.windows
        if !sessions.isEmpty || !dlnaWindows.isEmpty {
            menu.addItem(.separator())
            for (id, label) in sessions {
                let entry = menu.addItem(withTitle: label, action: #selector(showSession(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = id
            }
            for window in dlnaWindows {
                let entry = menu.addItem(withTitle: window.title, action: #selector(showDLNA(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = window
            }
            if sessions.count + dlnaWindows.count > 1 { action(menu, L("并排显示"), #selector(tile)) }
        }
        menu.addItem(.separator())
        action(menu, L("设置…"), #selector(showSettings), ",")
        action(menu, L("退出 AirSreen"), #selector(quit), "q")
    }
    private func action(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "") {
        menu.addItem(withTitle: title, action: action, keyEquivalent: key).target = self
    }
    @objc private func showSession(_ item: NSMenuItem) {
        if let id = item.representedObject as? UUID { NSApp.activate(ignoringOtherApps: true); receiver.show(id) }
    }
    @objc private func showDLNA(_ item: NSMenuItem) {
        guard let window = item.representedObject as? NSWindow, dlna.windows.contains(window) else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
    private func scheduleLayout() {
        guard !layoutPending else { return }
        layoutPending = true
        DispatchQueue.main.async { [weak self] in
            self?.layoutPending = false
            self?.tile()
        }
    }
    @objc private func tile() {
        layout.arrange(receiver.windows + dlna.windows)
    }
    @objc private func showDownloads() { DownloadManager.shared.show() }
    @objc private func quit() { NSApp.terminate(nil) }
    func alert(_ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "AirSreen"
        alert.informativeText = text
        alert.runModal()
    }
    @objc func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 380), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = L("AirSreen 设置")
            window.isReleasedWhenClosed = false
            let form = NSStackView()
            form.orientation = .vertical
            form.alignment = .leading
            form.spacing = 10
            name.placeholderString = L("例如：会议室电视")
            name.setAccessibilityLabel(L("投屏名称"))
            let title = NSTextField(labelWithString: L("投屏名称"))
            title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
            let versionLabel = NSTextField(labelWithString: L("AirScreen 版本 %@", version))
            versionLabel.textColor = .secondaryLabelColor
            form.addArrangedSubview(versionLabel)
            language.removeAllItems()
            language.addItems(withTitles: AppLanguage.titles)
            language.identifier = NSUserInterfaceItemIdentifier("settings.language")
            language.setAccessibilityLabel(L("语言"))
            language.target = self; language.action = #selector(changeLanguage)
            form.addArrangedSubview(NSStackView(views: [NSTextField(labelWithString: L("语言")), language]))
            languageNote.font = .systemFont(ofSize: 11)
            languageNote.textColor = .secondaryLabelColor
            form.addArrangedSubview(languageNote)
            languageNote.widthAnchor.constraint(equalTo: form.widthAnchor).isActive = true
            form.addArrangedSubview(title)
            form.addArrangedSubview(name)
            form.addArrangedSubview(login)
            pin.placeholderString = L("留空即可直接连接")
            pin.setAccessibilityLabel(L("AirPlay 四位连接码"))
            let advanced = NSStackView(views: [NSTextField(labelWithString: L("AirPlay 连接码")), pin])
            pin.widthAnchor.constraint(equalToConstant: 175).isActive = true
            form.addArrangedSubview(advanced)
            detail.textColor = .secondaryLabelColor
            detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            form.addArrangedSubview(detail)
            debug.target = self; debug.action = #selector(toggleDebug)
            exportLogs.target = self; exportLogs.action = #selector(exportDebug)
            debug.state = DebugLog.shared.enabled ? .on : .off
            exportLogs.isEnabled = DebugLog.shared.enabled
            form.addArrangedSubview(NSStackView(views: [debug, exportLogs]))
            playerEngineMenu.removeAllItems()
            playerEngineMenu.addItems(withTitles: ["VLCKit", "AVFoundation"])
            playerEngineMenu.identifier = NSUserInterfaceItemIdentifier("settings.playerEngine")
            playerEngineMenu.setAccessibilityLabel(L("直流播放引擎"))
            playerEngineMenu.target = self; playerEngineMenu.action = #selector(changePlayerEngine)
            form.addArrangedSubview(NSStackView(views: [NSTextField(labelWithString: L("直流播放引擎")), playerEngineMenu]))
            let engineNote = NSTextField(wrappingLabelWithString: L("仅影响链接直流播放，屏幕镜像不变；切换后对下一次投屏生效。"))
            engineNote.font = .systemFont(ofSize: 11)
            engineNote.textColor = .secondaryLabelColor
            form.addArrangedSubview(engineNote)
            engineNote.widthAnchor.constraint(equalTo: form.widthAnchor).isActive = true
            let note = NSTextField(wrappingLabelWithString: L("记录播放、网络和下载诊断；导出最近 30 分钟。日志可能包含媒体链接，请仅提供给可信的排查人员。"))
            note.font = .systemFont(ofSize: 11); note.textColor = .secondaryLabelColor
            form.addArrangedSubview(note)
            note.widthAnchor.constraint(equalTo: form.widthAnchor).isActive = true
            let save = NSButton(title: L("保存"), target: self, action: #selector(saveSettings))
            save.keyEquivalent = "\r"
            form.addArrangedSubview(save)
            window.contentView!.addSubview(form)
            form.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([form.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 24),
                form.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -24),
                form.centerYAnchor.constraint(equalTo: window.contentView!.centerYAnchor),
                name.widthAnchor.constraint(equalTo: form.widthAnchor), detail.widthAnchor.constraint(equalTo: form.widthAnchor)])
            login.target = self
            login.action = #selector(toggleLogin)
            window.contentView?.layoutSubtreeIfNeeded()
            window.setContentSize(NSSize(width: 460, height: max(380, form.fittingSize.height + 48)))
            window.center()
            settingsWindow = window
        }
        language.selectItem(at: AppLanguage.identifiers.firstIndex(of: AppLanguage.selection) ?? 0)
        playerEngineMenu.selectItem(at: receiver.settings.playerEngine == .vlc ? 0 : 1)
        name.stringValue = receiver.settings.name
        pin.stringValue = receiver.settings.pin
        refreshLogin()
        AppPresence.shared.show()
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    @objc private func changeLanguage() {
        guard AppLanguage.identifiers.indices.contains(language.indexOfSelectedItem) else { return }
        AppLanguage.select(AppLanguage.identifiers[language.indexOfSelectedItem])
    }
    @objc private func changePlayerEngine() {
        guard playerEngineMenu.indexOfSelectedItem >= 0 else { return }
        var updated = receiver.settings
        updated.playerEngine = playerEngineMenu.indexOfSelectedItem == 0 ? .vlc : .avFoundation
        updated.save()
        receiver.configure(updated)
        dlna.configure(updated)
    }
    @objc private func toggleDebug() {
        DebugLog.shared.setEnabled(debug.state == .on)
        exportLogs.isEnabled = DebugLog.shared.enabled
    }
    @objc private func exportDebug() {
        guard DebugLog.shared.enabled, let window = settingsWindow else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "AirScreen-debug-" + ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-") + ".log"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let destination = panel.url else { return }
            do { try DebugLog.shared.export(to: destination) }
            catch { self?.alert(L("无法导出日志：") + error.localizedDescription) }
        }
    }
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        for window in AppPresence.userWindows {
            let entry = menu.addItem(withTitle: window.title, action: #selector(showDockWindow(_:)), keyEquivalent: "")
            entry.target = self; entry.representedObject = window
        }
        return menu
    }
    @objc private func showDockWindow(_ item: NSMenuItem) {
        guard let window = item.representedObject as? NSWindow else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
    private func refreshLogin() {
        let status = SMAppService.mainApp.status
        login.state = status == .enabled || status == .requiresApproval ? .on : .off
        detail.stringValue = status == .requiresApproval ? L("请在「系统设置 → 通用 → 登录项」中允许 AirSreen。") : L("在同一局域网的设备上，打开「屏幕镜像」并选择上面的名称。")
    }
    @objc private func toggleLogin() {
        do {
            if login.state == .on { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            refreshLogin()
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch { refreshLogin(); alert(error.localizedDescription) }
    }
    @objc private func saveSettings() {
        do {
            var changed = receiver.settings
            changed.name = try ReceiverSettings.validName(name.stringValue)
            changed.pin = try ReceiverSettings.validPIN(pin.stringValue)
            changed.save()
            receiver.configure(changed)
            dlna.configure(changed)
            item.button?.toolTip = "AirSreen · " + changed.name
            settingsWindow?.close()
        } catch { detail.stringValue = error.localizedDescription }
    }
}
