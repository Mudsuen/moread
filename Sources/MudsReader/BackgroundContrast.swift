import AppKit
import ScreenCaptureKit
import ReaderCore

struct BackgroundSample {
    let windowFrame: NSRect
    let median: Double
}

// Screen pixels remain in memory only. Capture excludes this process and is cropped to the reader.
@MainActor final class BackgroundContrast {
    enum Status: Equatable { case idle, needsPermission, active, unavailable }

    nonisolated static let maxSampleWidth = 32
    nonisolated static let maxSampleHeight = 16

    var onSample: ((BackgroundSample) -> Void)?
    var onStatus: ((Status) -> Void)?
    private(set) var status: Status = .idle {
        didSet { if status != oldValue { onStatus?(status) } }
    }

    private weak var window: NSWindow?
    nonisolated(unsafe) private var timer: Timer?
    private var capturing = false
    private var enabled = false
    private var generation = 0
    private var content: SCShareableContent?
    private var contentDate = Date.distantPast
    private var lastCaptureDate = Date.distantPast
    private var lastSampledFrame = NSRect.zero
    private var lastMedian: Double?
    private var stableSamples = 0

    deinit {
        timer?.invalidate()
    }

    nonisolated static func captureDimensions(for rect: CGRect) -> (width: Int, height: Int) {
        let width = max(1, rect.width)
        let height = max(1, rect.height)
        let scale = min(1, CGFloat(maxSampleWidth) / width, CGFloat(maxSampleHeight) / height)
        return (max(2, Int((width * scale).rounded())), max(2, Int((height * scale).rounded())))
    }

    func update(window: NSWindow, enabled: Bool) {
        self.window = window
        self.enabled = enabled
        guard enabled, window.isVisible, !NSApp.isHidden else { stop(); return }
        if timer == nil {
            let t = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in
                Task { @MainActor in await self?.sample(force: false) }
            }
            t.tolerance = 0.12
            timer = t
            RunLoop.main.add(t, forMode: .common)
        }
        let moved = window.frame != lastSampledFrame
        if moved { stableSamples = 0 }
        Task { await sample(force: moved || status == .idle) }
    }

    func stop() {
        enabled = false
        generation += 1
        timer?.invalidate()
        timer = nil
        lastSampledFrame = .zero
        lastMedian = nil
        stableSamples = 0
        status = .idle
    }

    func requestPermission() {
        if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        if !CGPreflightScreenCaptureAccess() {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
            status = .needsPermission
        } else {
            content = nil
            lastCaptureDate = .distantPast
            Task { await sample(force: true) }
        }
    }

    private func minimumSampleInterval(for frame: NSRect) -> TimeInterval {
        if status == .needsPermission { return 2.0 }
        if frame != lastSampledFrame { return 0.15 }
        return stableSamples >= 3 ? 1.0 : 0.35
    }

    private func sample(force: Bool) async {
        guard enabled, let window, window.isVisible, !NSApp.isHidden else { stop(); return }
        // Skip ScreenCaptureKit work whenever the stealth window is occluded (another window/space/lock).
        guard window.occlusionState.contains(.visible) else { return }
        guard !capturing else { return }

        let now = Date()
        let frame = window.frame
        if !force, now.timeIntervalSince(lastCaptureDate) < minimumSampleInterval(for: frame) {
            return
        }

        guard CGPreflightScreenCaptureAccess() else {
            lastCaptureDate = now
            status = .needsPermission
            return
        }
        guard let screen = window.screen,
              let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
            status = .unavailable
            return
        }

        let sampledFrame = frame
        lastCaptureDate = now
        capturing = true
        defer {
            capturing = false
            // A move during the asynchronous capture invalidates that image. Resample once moved.
            if enabled, window.isVisible, window.occlusionState.contains(.visible), window.frame != sampledFrame {
                Task { await sample(force: true) }
            }
        }

        let token = generation
        do {
            if content == nil || now.timeIntervalSince(contentDate) > 30 {
                content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                contentDate = Date()
            }
            guard let content, let display = content.displays.first(where: { $0.displayID == displayID }) else {
                status = .unavailable
                return
            }
            let ownApps = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            // Never capture without excluding the reader: that would create color feedback.
            guard !ownApps.isEmpty else {
                self.content = nil
                status = .unavailable
                return
            }
            let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            let rect = CGRect(
                x: frame.minX - screen.frame.minX,
                y: screen.frame.maxY - frame.maxY,
                width: frame.width,
                height: frame.height
            ).intersection(CGRect(origin: .zero, size: screen.frame.size))
            guard rect.width > 1, rect.height > 1 else { return }

            let config = SCStreamConfiguration()
            config.sourceRect = rect
            let dims = Self.captureDimensions(for: rect)
            config.width = dims.width
            config.height = dims.height
            config.showsCursor = false
            config.capturesAudio = false

            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            guard token == generation, enabled, window.isVisible, window.occlusionState.contains(.visible), window.frame == frame else {
                return
            }
            let sample = await Task.detached(priority: .utility) { Self.sample(of: image, windowFrame: frame) }.value
            guard token == generation, enabled, window.isVisible, window.occlusionState.contains(.visible), window.frame == frame else {
                return
            }
            guard let sample else {
                status = .unavailable
                return
            }
            if frame == lastSampledFrame, let prev = lastMedian, abs(sample.median - prev) < 0.01 {
                stableSamples = min(stableSamples + 1, 10)
            } else {
                stableSamples = 0
            }
            lastSampledFrame = frame
            lastMedian = sample.median
            status = .active
            onSample?(sample)
        } catch {
            if token == generation {
                content = nil
                status = .unavailable
            }
        }
    }

    nonisolated static func sample(of image: CGImage, windowFrame: NSRect) -> BackgroundSample? {
        let width: Int
        let height: Int
        if image.width * image.height > maxSampleWidth * maxSampleHeight {
            let dims = captureDimensions(for: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            width = dims.width
            height = dims.height
        } else {
            width = image.width
            height = image.height
        }
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        return pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            let data = buffer.bindMemory(to: UInt8.self)
            var values: [Double] = []
            values.reserveCapacity(width * height)
            for i in stride(from: 0, to: data.count, by: 4) {
                // A transparent capture is missing data, not a black desktop.
                guard data[i + 3] >= 250 else { return nil }
                values.append(
                    0.2126 * ContrastMath.linear(Double(data[i]) / 255)
                        + 0.7152 * ContrastMath.linear(Double(data[i + 1]) / 255)
                        + 0.0722 * ContrastMath.linear(Double(data[i + 2]) / 255)
                )
            }
            guard !values.isEmpty else { return nil }
            values.sort()
            return BackgroundSample(windowFrame: windowFrame, median: values[values.count / 2])
        }
    }

    nonisolated static func luminance(of image: CGImage) -> Double? {
        let frame = NSRect(x: 0, y: 0, width: image.width, height: image.height)
        return sample(of: image, windowFrame: frame)?.median
    }
}
