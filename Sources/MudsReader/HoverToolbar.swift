import AppKit

struct HoverToolbarGeometry {
    static let minButtonDiameter: CGFloat = 22

    static func diameter(fontSize: CGFloat) -> CGFloat {
        max(minButtonDiameter, fontSize * 1.5)
    }

    static func buttonFrame(index: Int, fontSize: CGFloat) -> NSRect {
        let diameter = diameter(fontSize: fontSize), gap = max(3, fontSize * 0.4)
        return NSRect(x: 2 + CGFloat(index) * (diameter + gap), y: 2, width: diameter, height: diameter)
    }

    static func size(fontSize: CGFloat) -> NSSize {
        NSSize(width: buttonFrame(index: 2, fontSize: fontSize).maxX + 2, height: diameter(fontSize: fontSize) + 4)
    }

    static func frame(reader: NSRect, screen: NSRect, fontSize: CGFloat = 9, textTop: CGFloat? = nil) -> NSRect {
        let gap: CGFloat = 1, size = Self.size(fontSize: fontSize)
        // Place visible symbols beside the first text line, rather than stacking
        // the toolbar's padding on top of the reader's transparent top margin.
        let symbolBottom = 2 + diameter(fontSize: fontSize) * (1 - 0.58) / 2
        let bottom = textTop.map { $0 + 2 - symbolBottom } ?? reader.maxY + gap
        let above = NSRect(x: max(screen.minX, min(reader.minX + 2, screen.maxX - size.width)), y: bottom, width: size.width, height: size.height)
        if screen.contains(above) { return above }
        let left = NSRect(x: reader.minX - gap - size.width, y: min(reader.maxY, screen.maxY) - size.height, width: size.width, height: size.height)
        if screen.contains(left) { return left }
        return NSRect(x: max(screen.minX, min(reader.minX + 2, screen.maxX - size.width)), y: max(screen.minY, min(reader.minY - gap - size.height, screen.maxY - size.height)), width: size.width, height: size.height)
    }

    static func contains(_ point: NSPoint, reader: NSRect, toolbar: NSRect) -> Bool {
        if reader.contains(point) || toolbar.contains(point) { return true }
        if toolbar.minY >= reader.maxY { return NSRect(x: toolbar.minX, y: reader.maxY, width: toolbar.width, height: toolbar.minY - reader.maxY).contains(point) }
        if toolbar.maxX <= reader.minX { return NSRect(x: toolbar.maxX, y: toolbar.minY, width: reader.minX - toolbar.maxX, height: toolbar.height).contains(point) }
        return NSRect(x: toolbar.minX, y: toolbar.maxY, width: toolbar.width, height: max(0, reader.minY - toolbar.maxY)).contains(point)
    }
}

struct HoverVisibility {
    private var lastInside = Date.distantPast
    mutating func visible(inside: Bool, now: Date) -> Bool {
        if inside { lastInside = now }
        return inside || now.timeIntervalSince(lastInside) < 0.18
    }
    mutating func reset() { lastInside = .distantPast }
}

private final class HoverPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class TransparentToolbarView: NSView {
    var showBackdrop = false { didSet { if showBackdrop != oldValue { needsDisplay = true } } }
    var foregroundIsLight = true { didSet { if foregroundIsLight != oldValue { needsDisplay = true } } }

    override func draw(_ rect: NSRect) {
        if showBackdrop {
            let pill = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2, yRadius: bounds.height / 2)
            let fill = foregroundIsLight
                ? NSColor(srgbRed: 0.06, green: 0.06, blue: 0.07, alpha: 0.62)
                : NSColor(srgbRed: 0.96, green: 0.96, blue: 0.96, alpha: 0.72)
            let stroke = foregroundIsLight
                ? NSColor(srgbRed: 0.92, green: 0.93, blue: 0.94, alpha: 0.14)
                : NSColor(srgbRed: 0.09, green: 0.09, blue: 0.10, alpha: 0.12)
            fill.setFill()
            pill.fill()
            stroke.setStroke()
            pill.lineWidth = 1
            pill.stroke()
            return
        }
        NSColor(white: 0.5, alpha: 0.005).setFill()
        bounds.fill()
    }
}

final class FloatingCircleButton: NSButton {
    var symbol = "list.bullet" { didSet { needsDisplay = true } }
    var foreground = NSColor.labelColor { didSet { needsDisplay = true } }
    private(set) var hovering = false
    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        (cell as? NSButtonCell)?.highlightsBy = []
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    func resetHover() {
        guard hovering else { return }
        hovering = false
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if hovering {
            foreground.withAlphaComponent(0.10).setFill()
            NSBezierPath(ovalIn: bounds).fill()
        }
        let glyphSize = bounds.width * 0.58
        let tint = foreground.withAlphaComponent(hovering ? 1.0 : 0.88)
        let config = NSImage.SymbolConfiguration(pointSize: glyphSize, weight: .medium)
            .applying(.init(paletteColors: [tint]))
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return }
        let size = image.size
        let scale = (size.width > 0 && size.height > 0) ? min(glyphSize / size.width, glyphSize / size.height) : 1
        let drawSize = NSSize(width: size.width * scale, height: size.height * scale)
        let drawRect = NSRect(
            x: bounds.midX - drawSize.width / 2,
            y: bounds.midY - drawSize.height / 2,
            width: drawSize.width,
            height: drawSize.height
        )
        image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1)
    }
}

@MainActor final class HoverToolbar: NSObject {
    let panel: NSPanel
    let buttons: [FloatingCircleButton]
    weak var reader: NSWindow?
    var textTop: (() -> CGFloat?)?
    var onContents: (() -> Void)?
    var onSettings: (() -> Void)?
    var onPin: (() -> Void)?
    /// When driven by StealthInteraction's consolidated pointer monitor, HoverToolbar
    /// needs zero standalone polling timers or duplicate monitors.
    var usesExternalPointerDriver = false

    private let toolbarView: TransparentToolbarView
    nonisolated(unsafe) private var leaveWork: DispatchWorkItem?
    nonisolated(unsafe) private var standaloneLocalMonitor: Any?
    nonisolated(unsafe) private var standaloneGlobalMonitor: Any?
    private var visibility = HoverVisibility()
    private var enabled = false
    private var fontSize: CGFloat = 9
    private(set) var showsBackdrop = false

    init(reader: NSWindow) {
        self.reader = reader
        panel = HoverPanel(
            contentRect: NSRect(origin: .zero, size: HoverToolbarGeometry.size(fontSize: 9)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "Mread · 阅读工具"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let root = TransparentToolbarView(frame: NSRect(origin: .zero, size: HoverToolbarGeometry.size(fontSize: 9)))
        toolbarView = root
        panel.contentView = root
        buttons = (0..<3).map { index in
            let b = FloatingCircleButton(frame: HoverToolbarGeometry.buttonFrame(index: index, fontSize: 9))
            b.isBordered = false
            b.title = ""
            b.tag = index
            root.addSubview(b)
            return b
        }
        super.init()
        for (index, b) in buttons.enumerated() {
            b.symbol = ["list.bullet", "textformat.size", "pin.fill"][index]
            b.target = self
            b.action = #selector(activate(_:))
            b.toolTip = ["目录 ⌘F", "阅读设置 ⌘,", "取消置顶"][index]
            b.setAccessibilityLabel(["目录", "阅读设置", "取消置顶"][index])
        }
    }

    deinit {
        leaveWork?.cancel()
        if let standaloneLocalMonitor { NSEvent.removeMonitor(standaloneLocalMonitor) }
        if let standaloneGlobalMonitor { NSEvent.removeMonitor(standaloneGlobalMonitor) }
    }

    func update(enabled: Bool, pinned: Bool, tint: NSColor, fontSize: CGFloat = 9, showBackdrop: Bool = false) {
        self.enabled = enabled
        self.fontSize = fontSize
        self.showsBackdrop = showBackdrop
        let opaqueTint = tint.withAlphaComponent(1)
        let whiteComponent = opaqueTint.usingColorSpace(.genericGray)?.whiteComponent ?? 0.5
        toolbarView.showBackdrop = showBackdrop
        toolbarView.foregroundIsLight = whiteComponent >= 0.5
        for (index, button) in buttons.enumerated() {
            button.frame = HoverToolbarGeometry.buttonFrame(index: index, fontSize: fontSize)
            button.needsDisplay = true
        }
        buttons[2].symbol = pinned ? "pin.fill" : "pin"
        buttons[2].toolTip = pinned ? "取消置顶" : "置顶"
        buttons[2].setAccessibilityLabel(pinned ? "取消置顶" : "置顶")
        for b in buttons { b.foreground = opaqueTint }
        guard enabled else { stop(); return }
        if !usesExternalPointerDriver {
            installStandaloneMonitorsIfNeeded()
        } else {
            removeStandaloneMonitors()
        }
        refresh()
    }

    private func installStandaloneMonitorsIfNeeded() {
        if standaloneLocalMonitor == nil {
            standaloneLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
                self?.refresh()
                return event
            }
        }
        if standaloneGlobalMonitor == nil {
            standaloneGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
                guard Thread.isMainThread else { return }
                MainActor.assumeIsolated {
                    guard let self, let reader = self.reader else { return }
                    let near = reader.frame.insetBy(dx: -120, dy: -80)
                    guard self.panel.isVisible || near.contains(NSEvent.mouseLocation) else { return }
                    self.refresh()
                }
            }
        }
    }

    private func removeStandaloneMonitors() {
        if let standaloneLocalMonitor { NSEvent.removeMonitor(standaloneLocalMonitor) }
        standaloneLocalMonitor = nil
        if let standaloneGlobalMonitor { NSEvent.removeMonitor(standaloneGlobalMonitor) }
        standaloneGlobalMonitor = nil
    }

    func stop() {
        enabled = false
        leaveWork?.cancel()
        leaveWork = nil
        removeStandaloneMonitors()
        visibility.reset()
        hide()
    }

    private func hide() {
        leaveWork?.cancel()
        leaveWork = nil
        for button in buttons { button.resetHover() }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    func refresh() {
        leaveWork?.cancel()
        leaveWork = nil
        guard enabled, let reader, reader.isVisible, !NSApp.isHidden, reader.occlusionState.contains(.visible), let screen = reader.screen else {
            hide()
            visibility.reset()
            return
        }
        let frame = HoverToolbarGeometry.frame(reader: reader.frame, screen: screen.visibleFrame, fontSize: fontSize, textTop: textTop?())
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        panel.level = reader.level
        let inside = HoverToolbarGeometry.contains(NSEvent.mouseLocation, reader: reader.frame, toolbar: frame)
        if visibility.visible(inside: inside, now: Date()) {
            if panel.parent !== reader { reader.addChildWindow(panel, ordered: .above) }
            if !panel.isVisible { panel.orderFront(nil) }
            if !inside {
                let work = DispatchWorkItem { [weak self] in self?.refresh() }
                leaveWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.19, execute: work)
            }
        } else {
            hide()
        }
    }

    @objc private func activate(_ sender: NSButton) {
        switch sender.tag {
        case 0: onContents?()
        case 1: onSettings?()
        default: onPin?()
        }
    }
}
