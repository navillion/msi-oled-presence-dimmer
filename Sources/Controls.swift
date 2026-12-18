import AppKit

/// One "icon, slider, percent" line for the top of the menu.
final class SliderRow: NSView {
    private let icon = NSButton()
    private let slider = NSSlider()
    private let percent = NSTextField(labelWithString: "")
    private let symbol: (Double) -> String
    private let onChange: (Double) -> Void
    private let onIcon: (() -> Void)?

    /// `symbol` picks the SF Symbol for a fraction (0–1), `onIcon` makes the icon clickable.
    init(name: String, symbol: @escaping (Double) -> String, onIcon: (() -> Void)? = nil, onChange: @escaping (Double) -> Void) {
        self.symbol = symbol
        self.onChange = onChange
        self.onIcon = onIcon
        super.init(frame: NSRect(x: 0, y: 0, width: 280, height: 30))
        autoresizingMask = .width

        icon.isBordered = false
        icon.imagePosition = .imageOnly
        icon.target = self
        icon.action = #selector(iconClicked)
        icon.refusesFirstResponder = true
        icon.setAccessibilityLabel(onIcon == nil ? name : "Mute")
        slider.minValue = 0
        slider.maxValue = 1
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(moved)
        slider.setAccessibilityLabel(name)
        percent.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        percent.textColor = .secondaryLabelColor
        percent.alignment = .right
        [icon, slider, percent].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ fraction: Double) {
        slider.doubleValue = fraction
        refresh()
    }

    override func layout() {
        super.layout()
        let h = bounds.height, edge: CGFloat = 14
        icon.frame = NSRect(x: edge, y: (h - 20) / 2, width: 22, height: 20)
        percent.sizeToFit()
        percent.frame = NSRect(x: bounds.width - edge - 38, y: (h - percent.frame.height) / 2, width: 38, height: percent.frame.height)
        slider.frame = NSRect(x: icon.frame.maxX + 8, y: (h - 20) / 2, width: percent.frame.minX - icon.frame.maxX - 12, height: 20)
    }

    private func refresh() {
        percent.stringValue = "\(Int((slider.doubleValue * 100).rounded()))%"
        icon.image = NSImage(systemSymbolName: symbol(slider.doubleValue), accessibilityDescription: nil)
        icon.contentTintColor = .labelColor
    }

    @objc private func moved() { refresh(); onChange(slider.doubleValue) }
    @objc private func iconClicked() { onIcon?() }
}

/// The symbols macOS itself uses, with the same thresholds.
enum Symbols {
    static func brightness(_ f: Double) -> String { f < 1.0 / 3 ? "sun.min.fill" : "sun.max.fill" }
    static func volume(_ f: Double) -> String {
        f <= 0 ? "speaker.slash.fill" : f < 1.0 / 3 ? "speaker.wave.1.fill" : f < 2.0 / 3 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}
