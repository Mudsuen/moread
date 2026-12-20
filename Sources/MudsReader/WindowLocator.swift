import AppKit
import MudsUI

final class WindowLocator: NSView {
    nonisolated(unsafe) private var timer: Timer?
    private var started = Date.distantPast
    private var staticHighlight = false
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    override init(frame: NSRect) { super.init(frame: frame); isHidden = true; setAccessibilityElement(false) }
    required init?(coder: NSCoder) { fatalError() }
    deinit { timer?.invalidate() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func cancel() { timer?.invalidate(); timer = nil; staticHighlight = false; isHidden = true }

    func pulse() {
        timer?.invalidate()
        started = Date()
        isHidden = false
        if reduceMotion() {
            staticHighlight = true
            needsDisplay = true
            timer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: false) { [weak self] timer in
                timer.invalidate()
                guard let self else { return }
                self.staticHighlight = false
                self.isHidden = true
                self.timer = nil
            }
            return
        }
        staticHighlight = false
        needsDisplay = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            if Date().timeIntervalSince(self.started) > 1.4 {
                self.isHidden = true
                timer.invalidate()
                self.timer = nil
            } else {
                self.needsDisplay = true
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let alpha: Double
        if staticHighlight {
            alpha = 0.85
        } else {
            let fraction = min(1, Date().timeIntervalSince(started) / 1.4)
            alpha = 0.35 + 0.65 * sin(fraction * .pi)
        }
        MUTokens.AppKit.scrim.withAlphaComponent(alpha * 0.78).setStroke()
        let outer = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 7, yRadius: 7)
        outer.lineWidth = 3
        outer.stroke()
        MUTokens.AppKit.ink.withAlphaComponent(alpha * 0.92).setStroke()
        let inner = NSBezierPath(roundedRect: bounds.insetBy(dx: 3.5, dy: 3.5), xRadius: 5, yRadius: 5)
        inner.lineWidth = 1.5
        inner.stroke()
    }
}
