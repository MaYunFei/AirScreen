import AppKit
import ServiceManagement
import AirScreenCore

enum UIError: Error { case failed(String) }
func require(_ condition: Bool, _ reason: String) throws {
    if !condition { throw UIError.failed(reason) }
}
func descendants(of view: NSView) -> [NSView] {
    return [view] + view.subviews.flatMap { descendants(of: $0) }
}

signal(SIGPIPE, SIG_IGN)
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
    var code: Int32 = 0
    do {
        delegate.showSettings()
        guard let form = app.windows.first(where: { $0.title == L("AirSreen 设置") })?.contentView else {
            throw UIError.failed("settings window")
        }
        form.layoutSubtreeIfNeeded()
        let stack = form.subviews.compactMap { $0 as? NSStackView }.first!
        try require(stack.frame.minY >= 0 && stack.frame.maxY <= form.bounds.height, "localized settings clipped vertically")
        try require(stack.frame.minX >= 0 && stack.frame.maxX <= form.bounds.width, "localized settings clipped horizontally")
        let fields = descendants(of: form)
        let language = fields.compactMap { $0 as? NSPopUpButton }.first { $0.identifier?.rawValue == "settings.language" }!
        try require(language.numberOfItems == AppLanguage.identifiers.count, "missing language choices")
        let originalLanguage = AppLanguage.selection
        let globalLanguages = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String]
        for (index, identifier) in AppLanguage.identifiers.enumerated() {
            language.selectItem(at: index)
            app.sendAction(language.action!, to: language.target, from: language)
            try require(AppLanguage.selection == identifier, "language choice was not persisted")
        }
        AppLanguage.select(originalLanguage)
        try require(globalLanguages == UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String], "system language was changed")
        print("PASS language selector choices, persistence, system reset and global preference protection")
        guard let name = fields.compactMap({ $0 as? NSTextField }).first(where: { $0.isEditable && !($0 is NSSecureTextField) }),
              let pin = fields.compactMap({ $0 as? NSSecureTextField }).first,
              let save = fields.compactMap({ $0 as? NSButton }).first(where: { $0.title == L("保存") }),
              let login = fields.compactMap({ $0 as? NSButton }).first(where: { $0.title == L("登录 Mac 时自动启动") }) else {
            throw UIError.failed("settings controls")
        }
        let debug = fields.compactMap { $0 as? NSButton }.first { $0.title == L("Debug 日志") }!
        let export = fields.compactMap { $0 as? NSButton }.first { $0.title == L("导出日志…") }!
        try require(!export.isEnabled, "export enabled without debug")
        debug.performClick(nil)
        try require(export.isEnabled && DebugLog.shared.enabled, "debug toggle did not enable export")
        debug.performClick(nil)
        try require(!export.isEnabled && !DebugLog.shared.enabled, "debug toggle did not disable export")
        try require(app.activationPolicy() == .regular, "settings missing from Dock")
        form.window!.close(); AppPresence.shared.refresh()
        try require(app.activationPolicy() == .accessory, "Dock remained with no windows")
        delegate.showSettings()
        try require(app.activationPolicy() == .regular, "reopened settings missing from Dock")
        try require(fields.compactMap { $0 as? NSTextField }.contains { $0.stringValue == L("AirScreen 版本 %@", "0.3.5") }, "version not shown")
        print("PASS settings debug/export toggle, version, Dock presence and last-window hiding")
        if ProcessInfo.processInfo.environment["AIRSCREEN_TEST_SETTINGS_ONLY"] == "1" {
            _ = delegate.applicationShouldTerminate(app); exit(0)
        }
        let id = ReceiverSettings.load(host: "test").identifier
        name.stringValue = "投屏验证 " + String(UUID().uuidString.prefix(6))
        pin.stringValue = "0123"
        save.performClick(nil)
        let saved = ReceiverSettings.load(host: "test")
        try require(saved.name == name.stringValue && saved.pin == "0123" && saved.identifier == id, "save/rename")
        let menu = NSMenu()
        delegate.menuNeedsUpdate(menu)
        try require(menu.items.first?.title == saved.name, "status menu name")
        print("PASS packaged settings controls saved Chinese name and PIN and preserved identity")
        let service = SMAppService.mainApp
        let initial = service.status
        try require(initial == .notRegistered || initial == .notFound, "QA login item already active")
        defer {
            if service.status == .enabled || service.status == .requiresApproval { try? service.unregister() }
        }
        try require(login.state == .off, "initial login checkbox")
        login.performClick(nil)
        try require((service.status == .enabled || service.status == .requiresApproval) && login.state == .on, "register via checkbox")
        delegate.showSettings()
        try require(login.state == .on, "reopened settings read the login item")
        print(service.status == .enabled ? "PASS login checkbox enabled the macOS login item" : "PASS checkbox registered login item, pending system approval")
        login.performClick(nil)
        try require(service.status == .notRegistered || service.status == .notFound, "unregister via checkbox")
        delegate.showSettings()
        try require(login.state == .off, "unregistered status")
        print("PASS QA login item removed and settings status refreshed")
    } catch { fputs("FAIL \(error)\n", stderr); code = 1 }
    _ = delegate.applicationShouldTerminate(app)
    if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
    exit(code)
}
app.run()
