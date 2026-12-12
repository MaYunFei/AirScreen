import AppKit

// The menu-bar receiver remains running when its last window is closed.
final class AppPresence {
    static let shared = AppPresence()
    private var timer: Timer?
    static var userWindows: [NSWindow] {
        NSApp.windows.filter { ($0.isVisible || $0.isMiniaturized) && $0.styleMask.contains(.titled) && $0.level != .statusBar }
    }
    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.refresh() }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        refresh()
    }
    func show() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    }
    func refresh() {
        let policy: NSApplication.ActivationPolicy = Self.userWindows.isEmpty ? .accessory : .regular
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }
}
