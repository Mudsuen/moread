import AppKit
import ApplicationServices

struct ArrowChord {
    private var latched = false
    mutating func update(left: Bool, right: Bool) -> Bool {
        if !left && !right { latched = false }
        guard left && right && !latched else { return false }
        latched = true
        return true
    }
}

@MainActor final class ArrowVisibilityShortcut {
    static let chordDisallowedModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift]

    static var isAccessibilityTrusted: Bool { AXIsProcessTrusted() }

    var toggle: (() -> Void)?
    var canNavigate: () -> Bool = { true }
    var isEnabled: () -> Bool = { true }

    private var chord = ArrowChord()
    nonisolated(unsafe) private var localMonitor: Any?
    nonisolated(unsafe) private var globalMonitor: Any?
    nonisolated(unsafe) private var resignObserver: NSObjectProtocol?
    nonisolated(unsafe) private var activeObserver: NSObjectProtocol?
    nonisolated(unsafe) private var delivery: DispatchWorkItem?
    private var pending: NSEvent?
    private var forwarding = false
    private var suppressArrows = false
    private var localLeft = false
    private var localRight = false
    private var globalLeft = false
    private var globalRight = false

    var isMonitoring: Bool { localMonitor != nil || globalMonitor != nil }

    deinit {
        delivery?.cancel()
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
    }

    func start() {
        stop()
        guard isEnabled() else { return }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            self?.handleLocalEvent(event) ?? event
        }

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard event.keyCode == 123 || event.keyCode == 124 else { return }
            let keyCode = event.keyCode
            let isDown = event.type == .keyDown
            let modifiers = event.modifierFlags
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleGlobalKey(keyCode: keyCode, isDown: isDown, modifiers: modifiers)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleGlobalKey(keyCode: keyCode, isDown: isDown, modifiers: modifiers)
                }
            }
        }

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.resetKeyState() }
        }

        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.resetKeyState() }
        }
    }

    func handleLocalEvent(_ event: NSEvent) -> NSEvent? {
        guard isEnabled(), !forwarding, event.keyCode == 123 || event.keyCode == 124 else {
            return event
        }
        let isDown = event.type == .keyDown
        let hasModifiers = !event.modifierFlags.intersection(Self.chordDisallowedModifiers).isEmpty

        if isDown && hasModifiers {
            // Never count modified arrow shortcuts (e.g. ⌥⌘←, ⇧→) toward the bare ←+→ chord.
            if event.keyCode == 123 { localLeft = false } else { localRight = false }
            check(left: localLeft, right: localRight)
            return event
        }

        let wasSuppressed = suppressArrows
        if event.keyCode == 123 {
            localLeft = isDown
        } else {
            localRight = isDown
        }
        check(left: localLeft, right: localRight)
        if suppressArrows || (!isDown && wasSuppressed) { return nil }
        guard !hasModifiers else { return event }
        guard canNavigate() else { return event }
        if !isDown {
            flush()
            return event
        }
        if event.isARepeat { return event }
        flush()
        pending = event
        let work = DispatchWorkItem { [weak self] in self?.flush() }
        delivery = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
        return nil
    }

    func handleGlobalKey(keyCode: UInt16, isDown: Bool, modifiers: NSEvent.ModifierFlags = [], ignoreActiveCheck: Bool = false) {
        guard isEnabled(), ignoreActiveCheck || !NSApp.isActive else { return }
        guard keyCode == 123 || keyCode == 124 else { return }
        let hasModifiers = !modifiers.intersection(Self.chordDisallowedModifiers).isEmpty
        if isDown && hasModifiers {
            if keyCode == 123 { globalLeft = false } else { globalRight = false }
            check(left: globalLeft, right: globalRight)
            return
        }
        if keyCode == 123 {
            globalLeft = isDown
            let otherDown = CGEventSource.keyState(.hidSystemState, key: 124)
            globalRight = isDown ? (globalRight || otherDown) : (globalRight && otherDown)
        } else {
            globalRight = isDown
            let otherDown = CGEventSource.keyState(.hidSystemState, key: 123)
            globalLeft = isDown ? (globalLeft || otherDown) : (globalLeft && otherDown)
        }
        check(left: globalLeft, right: globalRight)
    }

    func resetKeyState() {
        cancelPending()
        localLeft = false
        localRight = false
        globalLeft = false
        globalRight = false
        suppressArrows = false
        chord = ArrowChord()
    }

    func check(left: Bool, right: Bool) {
        guard isEnabled() else {
            chord = ArrowChord()
            suppressArrows = false
            return
        }
        if !left && !right { suppressArrows = false }
        if chord.update(left: left, right: right) {
            delivery?.cancel()
            delivery = nil
            pending = nil
            suppressArrows = true
            toggle?()
        }
    }

    private func flush() {
        delivery?.cancel()
        delivery = nil
        guard let event = pending else { return }
        pending = nil
        guard canNavigate() else { return }
        forwarding = true
        NSApp.sendEvent(event)
        forwarding = false
    }

    func cancelPending() {
        delivery?.cancel()
        delivery = nil
        pending = nil
    }

    func stop() {
        delivery?.cancel()
        delivery = nil
        pending = nil
        localLeft = false
        localRight = false
        globalLeft = false
        globalRight = false
        chord = ArrowChord()
        suppressArrows = false
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        localMonitor = nil
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        globalMonitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        activeObserver = nil
    }
}
