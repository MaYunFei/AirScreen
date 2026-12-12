import AppKit

final class PicturePanel: NSObject {
    private let popover = NSPopover()
    private var current = PictureSettings()
    private var sliders: [(WritableKeyPath<PictureSettings, Double>, NSSlider)] = []
    private let flip = NSButton(checkboxWithTitle: L("水平翻转"), target: nil, action: nil)
    var changed: ((PictureSettings) -> Void)?

    override init() {
        super.init()
        let form = NSGridView()
        form.rowSpacing = 8
        func row(_ name: String, _ key: WritableKeyPath<PictureSettings, Double>, _ range: ClosedRange<Double>) {
            let slider = NSSlider(value: current[keyPath: key], minValue: range.lowerBound, maxValue: range.upperBound,
                                  target: self, action: #selector(apply))
            slider.setAccessibilityLabel(name)
            sliders.append((key, slider))
            form.addRow(with: [NSTextField(labelWithString: name), slider])
            slider.widthAnchor.constraint(equalToConstant: 145).isActive = true
        }
        row(L("亮度"), \.brightness, -0.5...0.5)
        row(L("对比度"), \.contrast, 0.5...2)
        row(L("饱和度"), \.saturation, 0...2)
        row(L("锐度"), \.sharpness, 0...1.5)
        row(L("色相"), \.hue, -Double.pi...Double.pi)
        flip.target = self; flip.action = #selector(apply)
        form.addRow(with: [flip, NSButton(title: L("恢复默认"), target: self, action: #selector(reset))])
        let vc = NSViewController()
        vc.view = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 225))
        vc.view.addSubview(form)
        form.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([form.centerXAnchor.constraint(equalTo: vc.view.centerXAnchor),
                                     form.centerYAnchor.constraint(equalTo: vc.view.centerYAnchor)])
        popover.contentViewController = vc
        popover.behavior = .transient
    }
    func show(_ button: NSButton) { popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY) }
    @objc private func apply() {
        for (key, slider) in sliders { current[keyPath: key] = slider.doubleValue }
        current.flipped = flip.state == .on
        changed?(current)
    }
    @objc private func reset() {
        let original = PictureSettings()
        for (key, slider) in sliders { slider.doubleValue = original[keyPath: key] }
        flip.state = .off; apply()
    }
}
