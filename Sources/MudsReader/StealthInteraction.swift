import AppKit

struct ResizeEdges: OptionSet {
    let rawValue: Int
    static let left = Self(rawValue: 1), right = Self(rawValue: 2), top = Self(rawValue: 4), bottom = Self(rawValue: 8)
}

// One input surface covers text, line gaps, margins and the empty remainder of a page.
final class StealthInteraction: NSView {
    var turnPage: ((NSEvent) -> Void)?
    var contextMenu: (() -> NSMenu?)?
    var toggleVisualVisibility: (() -> Void)?
    var onPointerActivity: (() -> Void)?
    var onInteractiveResizeChanged: ((Bool) -> Void)?
    var visuallyHidden = false {
        didSet {
            if visuallyHidden { cancelInteractiveResize() }
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
            // Keep reading text exposed to VoiceOver while visible; expose a single restore button only when concealed.
            setAccessibilityElement(visuallyHidden)
            if visuallyHidden {
                setAccessibilityRole(.button)
                setAccessibilityLabel("双击恢复阅读")
            }
        }
    }
    var focusText: (() -> Void)?
    private(set) var hovering = false
    var clearBackground = false
    private var hoverTrackingEnabled = false
    private var pointerInNeighborhood = false
    nonisolated(unsafe) private var localPointerMonitor: Any?
    nonisolated(unsafe) private var globalPointerMonitor: Any?
    nonisolated(unsafe) private var coalesceWork: DispatchWorkItem?
    private var lastPointerCheck: TimeInterval = 0
    private var tracking: NSTrackingArea?
    private var pressed: NSEvent?
    private var pressPoint = NSPoint.zero
    private var dragged = false
    private var resizing: ResizeEdges = []
    private var startFrame = NSRect.zero
    private var startScreenPoint = NSPoint.zero
    let edgeWidth: CGFloat = 9
    let cornerWidth: CGFloat = 16

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        setAccessibilityLabel("阅读窗口，可拖动或双击隐藏")
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        coalesceWork?.cancel()
        if let localPointerMonitor { NSEvent.removeMonitor(localPointerMonitor) }
        if let globalPointerMonitor { NSEvent.removeMonitor(globalPointerMonitor) }
    }

    var isHoverTracking: Bool { hoverTrackingEnabled }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { cancelInteractiveResize() }
        super.viewWillMove(toWindow: newWindow)
    }

    func cancelInteractiveResize() {
        let wasResizing = !resizing.isEmpty
        pressed = nil
        resizing = []
        dragged = false
        if wasResizing { onInteractiveResizeChanged?(false) }
    }

    func setHoverTracking(_ enabled: Bool) {
        if enabled {
            hoverTrackingEnabled = true
            if localPointerMonitor == nil {
                localPointerMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
                    self?.handlePointerMovement()
                    return event
                }
            }
            if globalPointerMonitor == nil {
                globalPointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
                    guard Thread.isMainThread else { return }
                    MainActor.assumeIsolated {
                        self?.handlePointerMovement()
                    }
                }
            }
            updateHover()
            onPointerActivity?()
        } else {
            hoverTrackingEnabled = false
            pointerInNeighborhood = false
            cancelInteractiveResize()
            coalesceWork?.cancel()
            coalesceWork = nil
            if let localPointerMonitor { NSEvent.removeMonitor(localPointerMonitor) }
            localPointerMonitor = nil
            if let globalPointerMonitor { NSEvent.removeMonitor(globalPointerMonitor) }
            globalPointerMonitor = nil
            if hovering {
                hovering = false
                needsDisplay = true
            }
        }
    }

    private func handlePointerMovement() {
        guard hoverTrackingEnabled, let window, !isHidden, window.isVisible else { return }
        let near = window.frame.insetBy(dx: -120, dy: -80)
        let inNeighborhood = near.contains(NSEvent.mouseLocation)
        // Fast-reject desktop mouse movement far outside the reader neighborhood.
        guard inNeighborhood || hovering || pointerInNeighborhood else { return }
        pointerInNeighborhood = inNeighborhood
        schedulePointerUpdate()
    }

    private func schedulePointerUpdate() {
        guard hoverTrackingEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let minInterval: TimeInterval = 0.05
        if now - lastPointerCheck >= minInterval {
            lastPointerCheck = now
            coalesceWork?.cancel()
            coalesceWork = nil
            updateHover()
            onPointerActivity?()
            return
        }
        guard coalesceWork == nil else { return }
        let delay = max(0.01, minInterval - (now - lastPointerCheck))
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.hoverTrackingEnabled else { return }
            self.coalesceWork = nil
            self.lastPointerCheck = ProcessInfo.processInfo.systemUptime
            self.updateHover()
            self.onPointerActivity?()
        }
        coalesceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool {
        guard visuallyHidden else { return false }
        toggleVisualVisibility?()
        return true
    }
    override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && bounds.contains(point) ? self : nil }

    func resizeEdges(at point: NSPoint) -> ResizeEdges {
        let left = point.x <= cornerWidth, right = point.x >= bounds.width - cornerWidth
        let bottom = point.y <= cornerWidth, top = point.y >= bounds.height - cornerWidth
        if left && bottom { return [.left, .bottom] }
        if left && top { return [.left, .top] }
        if right && bottom { return [.right, .bottom] }
        if right && top { return [.right, .top] }
        if point.x <= edgeWidth { return .left }
        if point.x >= bounds.width - edgeWidth { return .right }
        if point.y <= edgeWidth { return .bottom }
        if point.y >= bounds.height - edgeWidth { return .top }
        return []
    }

    private func cursor(for edges: ResizeEdges) -> NSCursor {
        let position: NSCursor.FrameResizePosition
        switch edges {
        case [.left, .top]: position = .topLeft
        case [.right, .top]: position = .topRight
        case [.left, .bottom]: position = .bottomLeft
        case [.right, .bottom]: position = .bottomRight
        case .left: position = .left
        case .right: position = .right
        case .top: position = .top
        default: position = .bottom
        }
        return .frameResize(position: position, directions: .all)
    }

    override func resetCursorRects() {
        guard !isHidden else { return }
        if visuallyHidden {
            addCursorRect(bounds, cursor: .arrow)
            return
        }
        addCursorRect(bounds, cursor: .openHand)
        let w = bounds.width, h = bounds.height, e = edgeWidth, c = cornerWidth
        let regions: [(NSRect, ResizeEdges)] = [
            (NSRect(x: 0, y: c, width: e, height: max(0, h - 2 * c)), .left),
            (NSRect(x: w - e, y: c, width: e, height: max(0, h - 2 * c)), .right),
            (NSRect(x: c, y: 0, width: max(0, w - 2 * c), height: e), .bottom),
            (NSRect(x: c, y: h - e, width: max(0, w - 2 * c), height: e), .top),
            (NSRect(x: 0, y: 0, width: c, height: c), [.left, .bottom]),
            (NSRect(x: w - c, y: 0, width: c, height: c), [.right, .bottom]),
            (NSRect(x: 0, y: h - c, width: c, height: c), [.left, .top]),
            (NSRect(x: w - c, y: h - c, width: c, height: c), [.right, .top])
        ]
        for (rect, edges) in regions { addCursorRect(rect, cursor: cursor(for: edges)) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
        window?.invalidateCursorRects(for: self)
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        pointerInNeighborhood = true
        needsDisplay = true
        onPointerActivity?()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
        onPointerActivity?()
    }

    override func mouseMoved(with event: NSEvent) {
        if !hovering {
            hovering = true
            pointerInNeighborhood = true
            needsDisplay = true
        }
        if visuallyHidden {
            NSCursor.arrow.set()
            return
        }
        let edges = resizeEdges(at: convert(event.locationInWindow, from: nil))
        if !edges.isEmpty { cursor(for: edges).set() } else { NSCursor.openHand.set() }
    }

    private func updateHover() {
        guard let window, !isHidden, window.isVisible else {
            if hovering {
                hovering = false
                needsDisplay = true
            }
            return
        }
        let local = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        let next = bounds.contains(local)
        if next != hovering {
            hovering = next
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering else { return }
        // While hovered, a visually imperceptible hit surface lets WindowServer route drags
        // through otherwise fully transparent pixels. At rest the background is exactly clear.
        if clearBackground || visuallyHidden {
            NSColor(white: 0.5, alpha: 0.005).setFill()
            bounds.fill()
        }
    }

    override func mouseDown(with event: NSEvent) {
        pressed = event
        pressPoint = event.locationInWindow
        dragged = false
        hovering = true
        needsDisplay = true
        resizing = visuallyHidden || event.clickCount > 1 ? [] : resizeEdges(at: convert(event.locationInWindow, from: nil))
        startFrame = window?.frame ?? .zero
        startScreenPoint = window?.convertPoint(toScreen: event.locationInWindow) ?? .zero
        if !resizing.isEmpty { onInteractiveResizeChanged?(true) }
        focusText?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard !visuallyHidden, pressed != nil, let window else { return }
        let screenPoint = window.convertPoint(toScreen: event.locationInWindow)
        let dx = screenPoint.x - startScreenPoint.x, dy = screenPoint.y - startScreenPoint.y
        guard dragged || hypot(dx, dy) >= 3 else { return }
        dragged = true
        if resizing.isEmpty {
            window.setFrameOrigin(NSPoint(x: startFrame.minX + dx, y: startFrame.minY + dy))
            return
        }
        var frame = startFrame
        if resizing.contains(.left) {
            frame.origin.x = min(startFrame.maxX - window.minSize.width, startFrame.minX + dx)
            frame.size.width = startFrame.maxX - frame.origin.x
        }
        if resizing.contains(.right) {
            frame.size.width = max(window.minSize.width, startFrame.width + dx)
        }
        if resizing.contains(.bottom) {
            frame.origin.y = min(startFrame.maxY - window.minSize.height, startFrame.minY + dy)
            frame.size.height = startFrame.maxY - frame.origin.y
        }
        if resizing.contains(.top) {
            frame.size.height = max(window.minSize.height, startFrame.height + dy)
        }
        window.setFrame(frame, display: true)
    }

    override func mouseUp(with event: NSEvent) {
        let wasResizing = !resizing.isEmpty
        defer {
            pressed = nil
            resizing = []
            if wasResizing { onInteractiveResizeChanged?(false) }
        }
        guard pressed != nil, !dragged, hypot(event.locationInWindow.x - pressPoint.x, event.locationInWindow.y - pressPoint.y) < 3 else { return }
        if event.clickCount > 1 && event.clickCount.isMultiple(of: 2) { toggleVisualVisibility?() }
    }

    override func rightMouseDown(with event: NSEvent) {
        if let menu = contextMenu?() { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }

    override func scrollWheel(with event: NSEvent) {
        if !visuallyHidden { turnPage?(event) }
    }
}
