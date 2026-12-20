import AppKit
import MudsUI
import ReaderCore

extension NSView {
    /// Resolves a dynamic NSColor to CGColor inside this view's effective appearance.
    func resolvedCGColor(_ color: NSColor) -> CGColor {
        var result = CGColor(gray: 0, alpha: 0)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            result = color.cgColor
        }
        return result
    }
}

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

    static func cgColor(_ color: NSColor, dark: Bool) -> CGColor {
        var result = CGColor(gray: 0, alpha: 0)
        if let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) {
            appearance.performAsCurrentDrawingAppearance {
                result = (color.usingColorSpace(.sRGB) ?? color).cgColor
            }
        }
        return result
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

/// Layer-backed NSView that automatically re-resolves its dynamic MudsUI token background
/// whenever its effective appearance changes.
final class ThemedLayerView: NSView {
    var backgroundToken: NSColor? {
        didSet { updateLayerAppearance() }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayerAppearance()
    }

    func updateLayerAppearance() {
        guard let backgroundToken else {
            layer?.backgroundColor = nil
            return
        }
        layer?.backgroundColor = resolvedCGColor(backgroundToken)
    }
}

/// Utility NSPanel that handles Esc cleanly (while deferring to active IME composition).
final class DismissablePanel: NSPanel {
    var onCancel: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        if let onCancel {
            onCancel()
        } else {
            performClose(sender)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53,
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            if let editor = firstResponder as? NSTextView, editor.hasMarkedText() {
                return super.performKeyEquivalent(with: event)
            }
            cancelOperation(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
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
        layer?.backgroundColor = hovering ? resolvedCGColor(MUTokens.AppKit.wash) : CGColor.clear
    }
}

/// Non-dimming MudsUI secondary pill button for AppKit chrome (replaces raw Aqua .rounded buttons).
final class ReaderPillButton: NSButton {
    private var hovering = false
    private var tracking: NSTrackingArea?

    init(title: String, symbol: String? = nil, accessibilityLabel: String? = nil, target: AnyObject?, action: Selector) {
        super.init(frame: .zero)
        self.title = title
        if let symbol, let symbolImage = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            let config = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
            self.image = symbolImage.withSymbolConfiguration(config) ?? symbolImage
            self.imagePosition = .imageLeading
            self.imageHugsTitle = true
        }
        isBordered = false
        (cell as? NSButtonCell)?.highlightsBy = []
        self.font = .systemFont(ofSize: 12.5, weight: .medium)
        self.contentTintColor = MUTokens.AppKit.ink
        self.target = target
        self.action = action
        self.toolTip = accessibilityLabel ?? title
        setAccessibilityLabel(accessibilityLabel ?? title)
        wantsLayer = true
        layer?.cornerRadius = 15
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 30).isActive = true
        refreshStyle()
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

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }

    private func refreshStyle() {
        attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
                .foregroundColor: MUTokens.AppKit.ink,
            ]
        )
        contentTintColor = MUTokens.AppKit.ink
        layer?.backgroundColor = resolvedCGColor(hovering ? MUTokens.AppKit.wash2 : MUTokens.AppKit.wash)
        layer?.borderColor = resolvedCGColor(hovering ? MUTokens.AppKit.edgeStrong : MUTokens.AppKit.edge)
    }
}

/// NSSearchField with MudsUI pick focus border instead of an unstyled missing focus ring.
final class ReaderSearchField: NSSearchField {
    private(set) var isFocusHighlighted = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        focusRingType = .none
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) { fatalError() }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            isFocusHighlighted = true
            updateFocusBorder()
        }
        return accepted
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        isFocusHighlighted = false
        updateFocusBorder()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateFocusBorder()
    }

    func updateFocusBorder() {
        let active = isFocusHighlighted || currentEditor() != nil
        if active {
            layer?.borderWidth = 1.5
            layer?.borderColor = resolvedCGColor(MUTokens.AppKit.pick.withAlphaComponent(0.75))
        } else {
            layer?.borderWidth = 0
            layer?.borderColor = nil
        }
    }
}

final class ReaderRowView: NSTableRowView {
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    override func drawSelection(in dirtyRect: NSRect) {
        MUTokens.AppKit.wash2.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 2), xRadius: 7, yRadius: 7).fill()
    }
}
