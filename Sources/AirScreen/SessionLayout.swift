import AppKit

/// Remembers each window's untiled frame while other sessions share its display.
final class SessionLayout {
    private struct Placement {
        var original: NSRect
        var tiled: NSRect
    }
    private var placements: [ObjectIdentifier: Placement] = [:]

    func arrange(_ windows: [NSWindow]) {
        let live = Set(windows.map(ObjectIdentifier.init))
        placements = placements.filter { live.contains($0.key) }
        for screen in NSScreen.screens {
            let visible = windows.filter {
                $0.screen == screen && $0.isVisible && !$0.isMiniaturized && !$0.styleMask.contains(.fullScreen)
            }.sorted { $0.windowNumber < $1.windowNumber }
            if visible.count == 1, let window = visible.first {
                if let placement = placements.removeValue(forKey: ObjectIdentifier(window)),
                   window.frame.equalTo(placement.tiled) {
                    window.setFrame(placement.original, display: true)
                }
            } else if visible.count > 1 {
                tile(visible, in: screen.visibleFrame)
            }
        }
    }

    private func tile(_ windows: [NSWindow], in bounds: NSRect) {
        let columns = Int(ceil(sqrt(Double(windows.count))))
        let rows = (windows.count + columns - 1) / columns
        let width = bounds.width / CGFloat(columns), height = bounds.height / CGFloat(rows)
        for (index, window) in windows.enumerated() {
            let key = ObjectIdentifier(window)
            let original = placements[key]?.original ?? window.frame
            let content = window.contentRect(forFrameRect: original).size
            guard content.width > 0, content.height > 0 else { continue }
            let titleHeight = original.height - content.height
            let aspect = window.contentAspectRatio
            let ratio = aspect.width > 0 && aspect.height > 0 ? aspect.width / aspect.height : content.width / content.height
            let w = min(width, max(1, height - titleHeight) * ratio)
            let h = w / ratio + titleHeight
            let x = bounds.minX + CGFloat(index % columns) * width + (width - w) / 2
            let y = bounds.maxY - CGFloat(index / columns + 1) * height + (height - h) / 2
            let frame = NSRect(x: round(x), y: round(y), width: floor(w), height: floor(h))
            if !window.frame.equalTo(frame) { window.setFrame(frame, display: true) }
            placements[key] = Placement(original: original, tiled: window.frame)
        }
    }
}
