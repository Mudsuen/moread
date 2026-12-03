import AppKit
import MudsUI
import ReaderCore

enum ReaderPalette {
    static var dark: Bool { NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }

    static func resolve(_ color: NSColor, dark: Bool) -> NSColor {
        var resolved = color
        if let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) {
            appearance.performAsCurrentDrawingAppearance {
                resolved = color.usingColorSpace(.sRGB) ?? color
            }
        }
        return resolved
    }

    static func canvas(dark: Bool) -> NSColor { resolve(MUTokens.AppKit.bg, dark: dark) }
    static func ink(dark: Bool) -> NSColor { resolve(MUTokens.AppKit.ink, dark: dark) }
    static func inkSecondary(dark: Bool) -> NSColor { resolve(MUTokens.AppKit.ink3, dark: dark) }
    static func edge(dark: Bool) -> NSColor { resolve(MUTokens.AppKit.edge, dark: dark) }

    static var accent: NSColor { MUTokens.AppKit.ink }
    static var panel: NSColor { MUTokens.AppKit.bg }
    static var card: NSColor { MUTokens.AppKit.card }
    static var wash: NSColor { MUTokens.AppKit.wash }
    static var wash2: NSColor { MUTokens.AppKit.wash2 }
    static var hairline: NSColor { MUTokens.AppKit.edge }
}

final class DimmingOverlay: NSView {
    var brightness: Double = 1 { didSet { needsDisplay = true } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(1 - ContrastMath.exposure(brightness)).setFill()
        bounds.fill()
    }
}

/// Borderless icon button matching MudsUI MUIconButtonStyle: soft wash circle on hover,
/// zero macOS pressed-state darkening or foreground opacity dimming.
final class ReaderIconButton: NSButton {
    private var hovering = false
    private var tracking: NSTrackingArea?

    init(symbol: String, label: String, target: AnyObject?, action: Selector) {
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        imagePosition = .imageOnly
        isBordered = false
        (cell as? NSButtonCell)?.highlightsBy = []
        self.target = target
        self.action = action
        contentTintColor = MUTokens.AppKit.ink3
        toolTip = label
        setAccessibilityLabel(label)
        wantsLayer = true
        layer?.cornerRadius = 15
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 30).isActive = true
        heightAnchor.constraint(equalToConstant: 30).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        refreshStyle()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        refreshStyle()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshStyle()
    }

    private func refreshStyle() {
        contentTintColor = hovering ? MUTokens.AppKit.ink : MUTokens.AppKit.ink3
        layer?.backgroundColor = hovering ? MUTokens.AppKit.wash.cgColor : NSColor.clear.cgColor
    }
}

final class ReaderRowView: NSTableRowView {
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    override func drawSelection(in dirtyRect: NSRect) {
        MUTokens.AppKit.wash2.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 2), xRadius: 7, yRadius: 7).fill()
    }
}
