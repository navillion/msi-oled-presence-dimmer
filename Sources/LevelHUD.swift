import AppKit
import SwiftUI

/// The level display shown when the keyboard changes something, drawn to look like the one in macOS 27.2.
/// (macOS can't be asked to show its own: the private OSD call still draws the old square in mid-screen.)
///
/// Sizes and timings are the system's, as measured by the Crisp project (MIT):
/// https://github.com/didriksg/crisp/blob/main/docs/osd-notes.md
final class LevelHUD {
    enum Kind { case brightness, volume }

    fileprivate static let size = CGSize(width: 308, height: 66)
    private static let margin: CGFloat = 4        // so nothing is cut off; must not reach the menu bar
    private static let inset = CGSize(width: 9.5, height: 10) // from the screen edge and the menu bar
    private static let hold: TimeInterval = 1.1

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        // Private, and only cosmetic: macOS draws glass flat and without its bright rim in windows it
        // considers inactive, which this one always is.
        @objc(_hasActiveAppearance) func hasActiveAppearance() -> Bool { true }
    }
    private final class Host: NSHostingView<HUDView> {
        var onHover: ((Bool) -> Void)?
        private var area: NSTrackingArea?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true } // drag without activating the app

        // SwiftUI's own onHover isn't reliable while another app is active, which is always the case here.
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
            addTrackingArea(a)
            area = a
        }
        override func mouseEntered(with event: NSEvent) {
            if event.trackingArea === area { onHover?(true) } else { super.mouseEntered(with: event) }
        }
        override func mouseExited(with event: NSEvent) {
            if event.trackingArea === area { onHover?(false) } else { super.mouseExited(with: event) }
        }
    }

    private let model = HUDModel()
    private let panel: Panel
    private var hide: DispatchWorkItem?
    private var isUp = false

    /// Called when the level is dragged in the display itself.
    var onSlide: ((Kind, Double) -> Void)?

    init() {
        let frame = NSRect(x: 0, y: 0, width: Self.size.width + 2 * Self.margin, height: Self.size.height + 2 * Self.margin)
        panel = Panel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.appearance = NSAppearance(named: .darkAqua) // the system's is dark in light mode too
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.alphaValue = 0
        let host = Host(rootView: HUDView(model: model))
        panel.contentView = host
        model.onSlide = { [weak self] in guard let self else { return }; self.onSlide?(self.model.kind, $0) }
        host.onHover = { [weak self] inside in
            guard let self, self.isUp else { return }
            self.model.hovering = inside
            if inside { self.hide?.cancel() } else { self.scheduleHide() }
        }
    }

    func show(_ kind: Kind, level: Double, on display: CGDirectDisplayID?) {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let screen = NSScreen.screens.first(where: { $0.deviceDescription[key] as? CGDirectDisplayID == display })
                ?? NSScreen.main else { return }
        let same = isUp && model.kind == kind, old = model.level
        model.kind = kind
        if same {
            withAnimation(.easeOut(duration: 0.13)) { model.level = level }
            if (level >= 1 && old < 1) || (level <= 0 && old > 0) { model.bounce += 1 }
        } else {
            model.level = level
        }

        if !isUp {
            isUp = true
            let v = screen.visibleFrame, right = onPixel(Self.inset.width, screen.backingScaleFactor)
            panel.setFrameOrigin(NSPoint(x: v.maxX - right - Self.size.width - Self.margin,
                                         y: v.maxY - Self.inset.height - Self.size.height - Self.margin))
            panel.orderFrontRegardless()
            withAnimation(.timingCurve(0, 0.55, 0.25, 1, duration: 0.48)) { model.open = true }
            fade(to: 1, 0.4, CAMediaTimingFunction(controlPoints: 0.3, 0.12, 0.3, 1))
        }
        if !model.hovering { scheduleHide() }
    }

    private func scheduleHide() {
        hide?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.close() }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hold, execute: work)
    }

    private func close() {
        isUp = false
        withAnimation(.timingCurve(0.15, 0.25, 0.3, 1, duration: 0.4)) { model.open = false }
        fade(to: 0, 0.4, CAMediaTimingFunction(controlPoints: 0.35, 0.25, 0.45, 1)) { [weak self] in
            guard let self, !self.isUp else { return }
            self.panel.orderOut(nil)
            self.model.hovering = false
        }
    }

    private func fade(to alpha: CGFloat, _ duration: TimeInterval, _ curve: CAMediaTimingFunction, then done: (() -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = duration
            c.timingFunction = curve
            panel.animator().alphaValue = alpha
        }, completionHandler: done)
    }
}

/// Rounded to whole pixels, so fine lines stay sharp on 1x monitors.
private func onPixel(_ x: CGFloat, _ scale: CGFloat) -> CGFloat { (x * scale).rounded() / scale }

private final class HUDModel: ObservableObject {
    @Published var kind = LevelHUD.Kind.brightness
    @Published var level = 0.0
    @Published var bounce = 0
    @Published var open = false
    @Published var hovering = false
    var onSlide: ((Double) -> Void)?

    var symbol: String { kind == .brightness ? Symbols.brightness(level) : Symbols.volume(level) }
}

private struct HUDView: View {
    @ObservedObject var model: HUDModel
    @Environment(\.displayScale) private var scale
    private static let barWidth: CGFloat = 214
    private var barStart: CGFloat { onPixel(62.5, scale) }

    var body: some View {
        let full = LevelHUD.size
        content
            .frame(width: full.width, height: full.height)
            .frame(width: model.open ? full.width : full.width - 29, height: model.open ? full.height : full.height - 6)
            .modifier(Glass())
            .frame(width: full.width, height: full.height, alignment: .top) // grows down from a fixed top edge
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.colorScheme, .dark)
    }

    private var content: some View {
        HStack(spacing: 0) {
            icon
                .transaction { $0.animation = nil } // symbols swap in place instead of sliding
                .frame(width: barStart, alignment: .leading)
            bar.frame(width: Self.barWidth)
            Spacer(minLength: 0)
        }
        .offset(y: scale > 1 ? -0.25 : 0)
    }

    @ViewBuilder private var icon: some View {
        let image = Image(systemName: model.symbol)
            .font(.system(size: 25.5, weight: .medium))
            .foregroundStyle(.white)
            .modifier(Bounce(count: model.bounce))
        // Suns are centered; speakers line up on the left, so they stay put as the waves come and go.
        if model.kind == .brightness { image.frame(width: 72.5) }
        else { image.padding(.leading, 16.25) }
    }

    @ViewBuilder private var bar: some View {
        if model.hovering {
            Slider(value: Binding(get: { model.level }, set: { model.level = $0; model.onSlide?($0) }), in: 0...1)
                .controlSize(.small)
                .tint(.white)
                .labelsHidden()
                .environment(\.controlActiveState, .key)
        } else {
            ZStack(alignment: .leading) {
                Segments(scale: scale).fill(.white.opacity(28.0 / 255)).blendMode(.plusLighter)
                Segments(scale: scale).fill(.white).mask(alignment: .leading) {
                    Rectangle().frame(width: Self.barWidth * min(max(model.level, 0), 1))
                }
            }
            .frame(height: 4)
        }
    }
}

/// A bar cut into 16 parts, rounded only at its two ends.
private struct Segments: Shape {
    let scale: CGFloat
    func path(in r: CGRect) -> Path {
        let n = 16, gap: CGFloat = 1, pitch = (r.width + gap) / CGFloat(n)
        var parts = Path()
        for i in 0..<n {
            let start = onPixel(CGFloat(i) * pitch, scale), end = onPixel(CGFloat(i + 1) * pitch, scale) - gap
            parts.addRect(CGRect(x: r.minX + start, y: r.minY, width: end - start, height: r.height))
        }
        return Path(Capsule().path(in: r).cgPath.intersection(parts.cgPath))
    }
}

private struct Glass: ViewModifier {
    func body(content: Content) -> some View {
        // This tint brings clear glass to the system display's tone, within a few levels from black to white.
        if #available(macOS 26, *) { content.glassEffect(.clear.tint(Color(white: 0.3).opacity(0.4)), in: .capsule) }
        else { content.background(.ultraThinMaterial, in: Capsule()) }
    }
}

private struct Bounce: ViewModifier {
    let count: Int
    func body(content: Content) -> some View {
        if #available(macOS 14, *) { content.symbolEffect(.bounce, value: count) } else { content }
    }
}
