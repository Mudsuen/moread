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
    var preflightScreenCapture: () -> Bool = { CGPreflightScreenCaptureAccess() }
    private(set) var status: Status = .idle {
        didSet { if status != oldValue { onStatus?(status) } }
    }

    private weak var window: NSWindow?
    nonisolated(unsafe) private var timer: Timer?
    nonisolated(unsafe) private var occlusionObserver: NSObjectProtocol?
    nonisolated(unsafe) private var screenSleepObserver: NSObjectProtocol?
    nonisolated(unsafe) private var screenWakeObserver: NSObjectProtocol?
    nonisolated(unsafe) private var activeObserver: NSObjectProtocol?
    private var capturing = false
    private var enabled = false
    private var screenAsleep = false
    private var generation = 0
    private var content: SCShareableContent?
    private var contentDate = Date.distantPast
    private var lastCaptureDate = Date.distantPast
    private var lastSampledFrame = NSRect.zero
    private var lastMedian: Double?
    private var stableSamples = 0

    var isTimerRunning: Bool { timer != nil }

    deinit {
        timer?.invalidate()
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        if let screenSleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(screenSleepObserver) }
        if let screenWakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(screenWakeObserver) }
    }

    nonisolated static func captureDimensions(for rect: CGRect) -> (width: Int, height: Int) {
        let width = max(1, rect.width)
        let height = max(1, rect.height)
        let scale = min(1, CGFloat(maxSampleWidth) / width, CGFloat(maxSampleHeight) / height)
        return (max(2, Int((width * scale).rounded())), max(2, Int((height * scale).rounded())))
    }

    func update(window: NSWindow, enabled: Bool) {
        let windowChanged = self.window !== window
        self.window = window
        self.enabled = enabled
        guard enabled, window.isVisible, !NSApp.isHidden else { stop(); return }
        installObserversIfNeeded(for: window, forceReinstallOcclusion: windowChanged)
        guard preflightScreenCapture() else {
            lastCaptureDate = Date()
            status = .needsPermission
            pauseTimer()
            return
        }
        let moved = window.frame != lastSampledFrame
        if moved { stableSamples = 0 }
        syncTimer()
        Task { await sample(force: moved || status == .idle) }
    }

    func stop() {
        enabled = false
        screenAsleep = false
        generation += 1
        pauseTimer()
        removeObservers()
        lastSampledFrame = .zero
        lastMedian = nil
        stableSamples = 0
        status = .idle
    }

    func requestPermission() {
        if !preflightScreenCapture() { _ = CGRequestScreenCaptureAccess() }
        if !preflightScreenCapture() {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
            status = .needsPermission
            pauseTimer()
        } else {
            content = nil
            lastCaptureDate = .distantPast
            syncTimer()
            Task { await sample(force: true) }
        }
    }

    func setScreenAsleepForTesting(_ asleep: Bool) {
        screenAsleep = asleep
        syncTimer()
    }

    private func pauseTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func syncTimer() {
        let shouldPoll = enabled
            && !screenAsleep
            && status != .needsPermission
            && window?.isVisible == true
            && !NSApp.isHidden
            && window?.occlusionState.contains(.visible) == true
        if shouldPoll {
            guard timer == nil else { return }
            let t = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in
                Task { @MainActor in await self?.sample(force: false) }
            }
            t.tolerance = 0.12
            timer = t
            RunLoop.main.add(t, forMode: .common)
        } else {
            pauseTimer()
        }
    }

    private func installObserversIfNeeded(for window: NSWindow, forceReinstallOcclusion: Bool) {
        if forceReinstallOcclusion, let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
            self.occlusionObserver = nil
        }
        if occlusionObserver == nil {
            occlusionObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.syncTimer()
                    if self.enabled, !self.screenAsleep, self.status != .needsPermission,
                       self.window?.occlusionState.contains(.visible) == true {
                        await self.sample(force: false)
                    }
                }
            }
        }
        if screenSleepObserver == nil {
            screenSleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.screensDidSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.screenAsleep = true
                    self.pauseTimer()
                }
            }
        }
        if screenWakeObserver == nil {
            screenWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.screensDidWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.screenAsleep = false
                    self.syncTimer()
                    if self.enabled, self.status != .needsPermission {
                        await self.sample(force: true)
                    }
                }
            }
        }
        if activeObserver == nil {
            activeObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.enabled, self.status == .needsPermission else { return }
                    if self.preflightScreenCapture() {
                        self.content = nil
                        self.lastCaptureDate = .distantPast
                        self.status = .idle
                        self.syncTimer()
                        await self.sample(force: true)
                    }
                }
            }
        }
    }

    private func removeObservers() {
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        activeObserver = nil
        if let screenSleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(screenSleepObserver) }
        screenSleepObserver = nil
        if let screenWakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(screenWakeObserver) }
        screenWakeObserver = nil
    }

    private func minimumSampleInterval(for frame: NSRect) -> TimeInterval {
        if status == .needsPermission { return 2.0 }
        if frame != lastSampledFrame { return 0.15 }
        return stableSamples >= 3 ? 1.0 : 0.35
    }

    private func sample(force: Bool) async {
        guard enabled, let window, window.isVisible, !NSApp.isHidden else { stop(); return }
        // Pause sampling whenever display sleeps or stealth window is occluded (another space/lock).
        guard !screenAsleep, window.occlusionState.contains(.visible) else {
            pauseTimer()
            return
        }
        guard !capturing else { return }

        let now = Date()
        let frame = window.frame
        if !force, now.timeIntervalSince(lastCaptureDate) < minimumSampleInterval(for: frame) {
            return
        }

        guard preflightScreenCapture() else {
            lastCaptureDate = now
            status = .needsPermission
            pauseTimer()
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
            if enabled, !screenAsleep, window.isVisible, window.occlusionState.contains(.visible), window.frame != sampledFrame {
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
            guard token == generation, enabled, !screenAsleep, window.isVisible, window.occlusionState.contains(.visible), window.frame == frame else {
                return
            }
            let sample = await Task.detached(priority: .utility) { Self.sample(of: image, windowFrame: frame) }.value
            guard token == generation, enabled, !screenAsleep, window.isVisible, window.occlusionState.contains(.visible), window.frame == frame else {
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
            syncTimer()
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
