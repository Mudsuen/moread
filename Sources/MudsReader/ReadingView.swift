import AppKit
import MudsUI
import ReaderCore

final class ReadingTextView: NSTextView {
    var turnPage: ((Int) -> Void)?
    var hideReader: (() -> Void)?
    var contextMenuProvider: (() -> NSMenu?)?

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard modifiers.isEmpty || (event.keyCode == 49 && modifiers == .shift) else { super.keyDown(with: event); return }
        switch event.keyCode {
        case 123, 126, 116: turnPage?(-1)
        case 124, 125, 121: turnPage?(1)
        case 49: turnPage?(event.modifierFlags.contains(.shift) ? -1 : 1)
        case 53: hideReader?()
        default: super.keyDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        contextMenuProvider?() ?? super.menu(for: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        if let menu = contextMenuProvider?() ?? menu {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        } else {
            super.rightMouseDown(with: event)
        }
    }
}

final class StealthWindow: NSWindow {
    @discardableResult func restoreSavedGeometry(named name: String) -> Bool { setFrameUsingName(name, force: true) }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class ReadingScrollView: NSScrollView {
    var canNavigate: () -> Bool = { true }
    var paged = true
    var turnPage: ((Int) -> Void)?
    private var accumulated: CGFloat = 0
    private var gestureTurned = false
    private var lastWheelTurn: TimeInterval = -.infinity
    override func scrollWheel(with event: NSEvent) {
        guard canNavigate() else { return }
        guard paged else { super.scrollWheel(with: event); return }
        // A trackpad gesture advances once; inertial events must not skip more pages.
        if !event.momentumPhase.isEmpty { return }
        if event.phase.contains(.began) { accumulated = 0; gestureTurned = false }
        let delta = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) ? event.scrollingDeltaY : event.scrollingDeltaX
        if !event.phase.isEmpty {
            accumulated += delta
            if !gestureTurned, abs(accumulated) >= 12 { gestureTurned = true; turnPage?(accumulated < 0 ? 1 : -1) }
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) { accumulated = 0; gestureTurned = false }
        } else if abs(delta) > 0.01, event.timestamp - lastWheelTurn >= 0.18 {
            lastWheelTurn = event.timestamp; turnPage?(delta < 0 ? 1 : -1)
        }
    }
}

final class ReaderSurface: NSView {
    /// Editorial desktop line measure cap from MudsUI (`edReadingWidth = 720pt`).
    static let maxReadingMeasure: CGFloat = MUTokens.edReadingWidth
    static let defaultMargin: CGFloat = 48

    /// Applies the user's margin setting smoothly across narrow, default, and wide desktop
    /// widths while centering around MudsUI's 720pt editorial measure at the 48pt default.
    static func horizontalInset(forWidth width: CGFloat, stealth: Bool, margin: Double) -> CGFloat {
        guard !stealth else { return 10 }
        let clampedMargin = min(max(CGFloat(margin), 16), 160)
        let base = min(clampedMargin, max(16, width * 0.16))
        let desiredMeasure = max(320, maxReadingMeasure - (clampedMargin - defaultMargin) * 2)
        return max(base, (width - desiredMeasure) / 2)
    }

    let scroll = ReadingScrollView()
    let text = ReadingTextView()
    let interaction = StealthInteraction(frame: .zero)
    let locator = WindowLocator(frame: .zero)
    var toggleVisualVisibility: (() -> Void)?
    private(set) var visuallyHidden = false
    private var readingBackground: CGColor?
    private(set) var foregroundColor = MUTokens.AppKit.ink
    private var textOpacity = 1.0
    private var exposure = 1.0
    private var baseDark = true
    private var adaptiveWhite: Bool?
    private var backgroundSample: BackgroundSample?
    private var adaptiveEnabled = false
    private var brightness = 1.0
    private var backgroundOpacity = 1.0
    private var panelLuminance = 0.0
    var didScroll: ((Int) -> Void)?
    nonisolated(unsafe) private var observer: NSObjectProtocol?
    private var lastSize = NSSize.zero
    private var changing = false
    private var source = NSAttributedString(string: "")
    private var layoutInputs: ReaderLayoutInputs?
    private(set) var pageRanges: [NSRange] = []
    private(set) var pageIndex = 0
    private(set) var mode: ReadingMode = .paged
    var displayedRange: NSRange {
        mode == .paged
            ? (pageRanges.indices.contains(pageIndex) ? pageRanges[pageIndex] : NSRange(location: 0, length: 0))
            : NSRange(location: 0, length: source.length)
    }
    var anchor = 0
    var stealth = false
    private var readingMargin: Double = 48

    // Cached top-glyph vertical offset inside window coordinates to avoid 80ms glyph scans.
    private var visibleTextTopDirty = true
    private var cachedVisibleTextTopInWindow: CGFloat?
    private(set) var visibleTextTopComputations = 0

    // Live-resize / interactive-reflow pagination coalescing.
    private(set) var interactiveReflow = false
    private var fullPaginationPending = false
    private var pendingPaginationAnchor = 0
    nonisolated(unsafe) private var paginateWork: DispatchWorkItem?
    private(set) var fullPaginationCount = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        scroll.drawsBackground = false; scroll.borderType = .noBorder
        scroll.autohidesScrollers = true; scroll.scrollerStyle = .overlay
        text.isEditable = false; text.isSelectable = true; text.isRichText = false; text.drawsBackground = false
        text.isHorizontallyResizable = false; text.isVerticallyResizable = true
        text.autoresizingMask = [.width]; text.textContainer?.widthTracksTextView = true; text.textContainer?.lineFragmentPadding = 0
        scroll.documentView = text; addSubview(scroll); addSubview(interaction); addSubview(locator)
        interaction.isHidden = true
        interaction.contextMenu = { [weak self] in self?.text.contextMenuProvider?() ?? self?.text.menu }
        interaction.turnPage = { [weak self] in self?.scroll.scrollWheel(with: $0) }
        interaction.focusText = { [weak self] in
            guard let self else { return }
            self.window?.makeKeyAndOrderFront(nil)
            self.window?.makeFirstResponder(self.text)
        }
        interaction.toggleVisualVisibility = { [weak self] in self?.toggleVisualVisibility?() }
        interaction.onInteractiveResizeChanged = { [weak self] active in self?.setInteractiveReflow(active) }
        scroll.turnPage = { [weak self] in self?.text.turnPage?($0) }
        scroll.contentView.postsBoundsChangedNotifications = true
        observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            guard let self, !self.changing, self.mode == .scrolling else { return }
            self.invalidateVisibleTextTop()
            let current = self.visibleCharacter()
            self.anchor = current
            self.applyUniformContrast()
            self.didScroll?(current)
        }
        setAccessibilityLabel("阅读正文"); text.setAccessibilityLabel("阅读正文")
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        paginateWork?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func setInteractiveReflow(_ active: Bool) {
        interactiveReflow = active
        if !active { flushPendingPagination() }
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        flushPendingPagination()
    }

    func flushPendingPagination() {
        paginateWork?.cancel()
        paginateWork = nil
        guard fullPaginationPending, mode == .paged else {
            fullPaginationPending = false
            return
        }
        fullPaginationPending = false
        let target = pendingPaginationAnchor
        changing = true
        paginate(anchoredAt: target)
        showPage(containing: target)
        changing = false
        invalidateVisibleTextTop()
        applyUniformContrast()
    }

    private func scheduleFullPagination(anchoredAt character: Int) {
        fullPaginationPending = true
        pendingPaginationAnchor = character
        paginateWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.flushPendingPagination()
        }
        paginateWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    private func invalidateVisibleTextTop() {
        visibleTextTopDirty = true
    }

    override func layout() {
        let oldAnchor = anchor
        changing = true
        super.layout()
        scroll.frame = bounds; interaction.frame = bounds; locator.frame = bounds
        let size = scroll.contentSize
        text.textContainerInset.width = Self.horizontalInset(forWidth: size.width, stealth: stealth, margin: readingMargin)
        text.frame.size.width = max(20, size.width)
        text.textContainer?.containerSize = NSSize(width: max(10, size.width - text.textContainerInset.width * 2), height: .greatestFiniteMagnitude)
        if lastSize != size {
            lastSize = size
            invalidateVisibleTextTop()
            if mode == .paged {
                if inLiveResize || interactiveReflow {
                    previewSinglePage(from: oldAnchor)
                    scheduleFullPagination(anchoredAt: oldAnchor)
                } else {
                    paginateWork?.cancel()
                    paginateWork = nil
                    fullPaginationPending = false
                    paginate(anchoredAt: oldAnchor)
                    showPage(containing: oldAnchor)
                }
            } else {
                updateDocumentHeight()
                restore(oldAnchor)
            }
        } else if mode == .scrolling {
            updateDocumentHeight()
        }
        changing = false
        applyUniformContrast()
    }

    private func updateDocumentHeight() {
        guard let layout = text.layoutManager, let container = text.textContainer else { return }
        layout.ensureLayout(for: container)
        text.frame.size.height = max(scroll.contentSize.height, layout.usedRect(for: container).height + text.textContainerInset.height * 2 + 8)
    }

    private func resolvedStealthInk(prefersWhite: Bool?) -> NSColor {
        let ink = ReaderPalette.ink(dark: prefersWhite ?? baseDark)
        return ink.withAlphaComponent(ContrastMath.textAlpha(brightness: brightness, opacity: textOpacity))
    }

    func display(
        _ string: String,
        fontSize: CGFloat,
        brightness: Double,
        stealth: Bool,
        character: Int,
        dark: Bool,
        fontName: String,
        lineHeight: Double,
        paragraphSpacing: Double,
        margin: Double,
        mode: ReadingMode = .paged,
        backgroundOpacity: Double = 1,
        textOpacity: Double = 1,
        adaptiveText: Bool = false
    ) {
        let inputs = ReaderLayoutInputs(
            text: string, fontSize: fontSize, stealth: stealth, fontName: fontName,
            lineHeight: lineHeight, paragraphSpacing: paragraphSpacing, margin: margin, mode: mode
        )
        changing = true
        self.textOpacity = textOpacity
        exposure = stealth ? ContrastMath.exposure(brightness) : 1
        self.brightness = brightness
        self.backgroundOpacity = backgroundOpacity
        self.baseDark = dark
        adaptiveEnabled = adaptiveText && stealth && backgroundOpacity < 1
        let baseCanvas = ReaderPalette.canvas(dark: dark)
        panelLuminance = ContrastMath.linear(Double(baseCanvas.greenComponent) * exposure)
        if !adaptiveEnabled { backgroundSample = nil }
        if !adaptiveText || !stealth || backgroundOpacity >= 1 { adaptiveWhite = nil }
        interaction.clearBackground = backgroundOpacity == 0

        let background: NSColor
        if stealth {
            background = NSColor(
                srgbRed: baseCanvas.redComponent * exposure,
                green: baseCanvas.greenComponent * exposure,
                blue: baseCanvas.blueComponent * exposure,
                alpha: backgroundOpacity
            )
        } else {
            background = baseCanvas
        }
        let foreground = stealth ? resolvedStealthInk(prefersWhite: adaptiveWhite) : ReaderPalette.ink(dark: dark)
        readingBackground = resolvedCGColor(background)
        layer?.backgroundColor = visuallyHidden ? CGColor.clear : readingBackground

        if layoutInputs == inputs, character == visibleCharacter() {
            // Color and opacity do not change glyph geometry. Preserve pagination,
            // the reading anchor and selection instead of replacing the chapter.
            updateForegroundColor(foreground)
            changing = false
            layoutSubtreeIfNeeded()
            applyUniformContrast()
            return
        }

        paginateWork?.cancel()
        paginateWork = nil
        fullPaginationPending = false
        invalidateVisibleTextTop()

        layoutInputs = inputs
        self.mode = mode; self.stealth = stealth; readingMargin = margin
        interaction.isHidden = !stealth
        scroll.paged = mode == .paged; scroll.hasVerticalScroller = !stealth && mode == .scrolling
        text.isSelectable = !stealth; text.isVerticallyResizable = mode == .scrolling
        text.textContainerInset = NSSize(width: Self.horizontalInset(forWidth: scroll.contentSize.width, stealth: stealth, margin: margin), height: stealth ? 7 : 24)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = lineHeight
        paragraph.paragraphSpacing = paragraphSpacing
        paragraph.lineBreakMode = .byWordWrapping
        let font: NSFont
        switch fontName {
        case "serif": font = NSFont(name: "Songti SC", size: fontSize) ?? .systemFont(ofSize: fontSize)
        case "kai": font = NSFont(name: "Kaiti SC", size: fontSize) ?? .systemFont(ofSize: fontSize)
        case "mono": font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        default: font = .systemFont(ofSize: fontSize)
        }
        foregroundColor = foreground
        let attributed = NSMutableAttributedString(string: string, attributes: [.font: font, .foregroundColor: foreground, .paragraphStyle: paragraph])
        // Keep UTF-16 offsets stable while making paragraph spacing independent of blank lines.
        let empty = NSMutableParagraphStyle(); empty.minimumLineHeight = 1; empty.maximumLineHeight = 1
        let emptyFont = NSFont.systemFont(ofSize: 1)
        let ns = string as NSString; var remaining = NSRange(location: 0, length: ns.length)
        attributed.beginEditing()
        while remaining.length > 0 {
            let found = ns.range(of: "\n\n", range: remaining); if found.location == NSNotFound { break }
            attributed.addAttributes([.font: emptyFont, .paragraphStyle: empty], range: NSRange(location: found.location + 1, length: 1))
            let next = NSMaxRange(found); remaining = NSRange(location: next, length: ns.length - next)
        }
        attributed.endEditing()
        source = attributed
        if mode == .scrolling { text.textStorage?.setAttributedString(source) }
        anchor = character; lastSize = .zero
        changing = false; needsLayout = true; layoutSubtreeIfNeeded()
    }

    /// Lightweight single-page layout from `character` used only during active live-resize drags
    /// so we render instant text wrap without laying out every page of a long chapter per frame.
    private func previewSinglePage(from character: Int) {
        guard source.length > 0 else {
            pageRanges = []
            pageIndex = 0
            showCurrentPage()
            return
        }
        let nsSource = source.string as NSString
        let raw = min(max(0, character), source.length - 1)
        let fixedStart = nsSource.rangeOfComposedCharacterSequence(at: raw).location
        let sliceLength = min(source.length - fixedStart, 4096)
        let slice = NSRange(location: fixedStart, length: sliceLength)
        let size = NSSize(
            width: max(10, scroll.contentSize.width - text.textContainerInset.width * 2),
            height: max(1, scroll.contentSize.height - text.textContainerInset.height * 2)
        )
        let storage = NSTextStorage(attributedString: source.attributedSubstring(from: slice))
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(containerSize: size)
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        let glyphs = layout.glyphRange(for: container)
        let range: NSRange
        if glyphs.length > 0 {
            range = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        } else {
            let seq = nsSource.rangeOfComposedCharacterSequence(at: fixedStart)
            range = NSRange(location: 0, length: max(1, min(sliceLength, seq.length)))
        }
        pageRanges = [NSRange(location: fixedStart, length: max(1, NSMaxRange(range)))]
        pageIndex = 0
        showCurrentPage()
    }

    private func paginate(anchoredAt character: Int) {
        fullPaginationCount += 1
        pageRanges = []
        guard source.length > 0 else { return }
        let nsSource = source.string as NSString
        let raw = min(max(0, character), source.length - 1)
        let fixedStart = nsSource.rangeOfComposedCharacterSequence(at: raw).location
        let size = NSSize(
            width: max(10, scroll.contentSize.width - text.textContainerInset.width * 2),
            height: max(1, scroll.contentSize.height - text.textContainerInset.height * 2)
        )
        // Make the current first character an explicit page boundary. Resizing never pulls
        // earlier text into the current page; prefix/suffix still cover the source exactly once.
        for part in [NSRange(location: 0, length: fixedStart), NSRange(location: fixedStart, length: source.length - fixedStart)] where part.length > 0 {
            var storage = NSTextStorage(attributedString: source.attributedSubstring(from: part))
            var layout = NSLayoutManager()
            storage.addLayoutManager(layout)
            var layoutOrigin = 0
            var end = 0
            var containerCannotFitLine = false
            while end < part.length {
                if !containerCannotFitLine {
                    let container = NSTextContainer(containerSize: size)
                    container.lineFragmentPadding = 0
                    layout.addTextContainer(container)
                    layout.ensureLayout(for: container)
                    let glyphs = layout.glyphRange(for: container)
                    if glyphs.length > 0 {
                        let range = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                        let nextEnd = layoutOrigin + NSMaxRange(range)
                        if nextEnd > end {
                            pageRanges.append(NSRange(location: part.location + end, length: nextEnd - end))
                            end = nextEnd
                            continue
                        }
                    }
                }
                // Container could not lay out even a single glyph at this position: always make
                // forward progress by at least one composed character sequence so text is never dropped.
                let seq = nsSource.rangeOfComposedCharacterSequence(at: part.location + end)
                let nextEnd = min(part.length, max(end + 1, NSMaxRange(seq) - part.location))
                pageRanges.append(NSRange(location: part.location + end, length: nextEnd - end))
                end = nextEnd
                if end < part.length && !containerCannotFitLine {
                    let remaining = NSRange(location: part.location + end, length: part.length - end)
                    storage = NSTextStorage(attributedString: source.attributedSubstring(from: remaining))
                    layout = NSLayoutManager()
                    storage.addLayoutManager(layout)
                    layoutOrigin = end
                    let probe = NSTextContainer(containerSize: size)
                    probe.lineFragmentPadding = 0
                    layout.addTextContainer(probe)
                    layout.ensureLayout(for: probe)
                    let probeGlyphs = layout.glyphRange(for: probe)
                    if probeGlyphs.length > 0 {
                        let range = layout.characterRange(forGlyphRange: probeGlyphs, actualGlyphRange: nil)
                        let probeNext = layoutOrigin + NSMaxRange(range)
                        if probeNext > end {
                            pageRanges.append(NSRange(location: part.location + end, length: probeNext - end))
                            end = probeNext
                            continue
                        }
                    }
                    containerCannotFitLine = true
                }
            }
        }
    }

    private func showPage(containing character: Int) {
        guard !pageRanges.isEmpty else { anchor = character; return }
        let index = min(max(0, character), max(0, source.length - 1))
        pageIndex = pageRanges.firstIndex(where: { NSLocationInRange(index, $0) }) ?? max(0, pageRanges.count - 1)
        showCurrentPage()
    }

    private func showCurrentPage() {
        let wasChanging = changing; changing = true
        let range = displayedRange
        text.textStorage?.setAttributedString(source.attributedSubstring(from: range))
        text.textStorage?.addAttribute(.foregroundColor, value: foregroundColor, range: NSRange(location: 0, length: range.length))
        text.frame.size.height = scroll.contentSize.height
        text.layoutManager?.ensureLayout(for: text.textContainer!)
        scroll.contentView.scroll(to: .zero); scroll.reflectScrolledClipView(scroll.contentView)
        anchor = range.location; changing = wasChanging
        invalidateVisibleTextTop()
        applyUniformContrast()
    }

    func visibleTextTopOnScreen() -> CGFloat? {
        guard let window else { return nil }
        if visibleTextTopDirty {
            cachedVisibleTextTopInWindow = computeVisibleTextTopInWindow()
            visibleTextTopDirty = false
        }
        guard let topInWindow = cachedVisibleTextTopInWindow else { return nil }
        return window.convertToScreen(NSRect(x: 0, y: topInWindow, width: 0, height: 0)).minY
    }

    private func computeVisibleTextTopInWindow() -> CGFloat? {
        visibleTextTopComputations += 1
        guard let layout = text.layoutManager, let container = text.textContainer else { return nil }
        layout.ensureLayout(for: container)
        let origin = text.textContainerOrigin, visible = text.visibleRect
        let glyphs = layout.glyphRange(forBoundingRect: visible.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        let string = text.string as NSString
        for glyph in glyphs.location..<NSMaxRange(glyphs) {
            let range = layout.characterRange(forGlyphRange: NSRange(location: glyph, length: 1), actualGlyphRange: nil)
            guard NSMaxRange(range) <= string.length,
                  !string.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                .offsetBy(dx: origin.x, dy: origin.y)
                .intersection(visible)
            if !rect.isEmpty {
                return text.convert(rect, to: nil).maxY
            }
        }
        return nil
    }

    func setVisualHidden(_ hidden: Bool) {
        visuallyHidden = hidden
        scroll.alphaValue = hidden ? 0 : 1
        text.setAccessibilityElement(!hidden)
        layer?.backgroundColor = hidden ? CGColor.clear : readingBackground
        interaction.visuallyHidden = hidden
        if hidden { locator.cancel() }
    }

    func applyAdaptiveColor(_ prefersWhite: Bool?) {
        guard stealth, adaptiveWhite != prefersWhite else { return }
        adaptiveWhite = prefersWhite
        updateForegroundColor(resolvedStealthInk(prefersWhite: prefersWhite))
    }

    private func updateForegroundColor(_ color: NSColor) {
        guard foregroundColor != color else { return }
        foregroundColor = color
        text.textStorage?.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: (text.string as NSString).length))
    }

    func applyBackgroundSample(_ sample: BackgroundSample?) {
        backgroundSample = sample
        adaptiveEnabled = sample != nil && stealth && backgroundOpacity < 1
        applyUniformContrast()
    }

    private func applyUniformContrast() {
        guard adaptiveEnabled, !visuallyHidden, let sample = backgroundSample,
              let window, sample.windowFrame == window.frame else { return }
        let background = sample.median * (1 - backgroundOpacity) + panelLuminance * backgroundOpacity
        applyAdaptiveColor(ContrastMath.prefersWhite(backgroundLuminance: background, brightness: brightness, textOpacity: textOpacity, previous: adaptiveWhite))
    }

    func visibleCharacter() -> Int {
        if mode == .paged { return displayedRange.location }
        guard let layout = text.layoutManager, let container = text.textContainer, !text.string.isEmpty else { return 0 }
        layout.ensureLayout(for: container)
        let glyphCount = layout.numberOfGlyphs
        guard glyphCount > 0 else { return 0 }
        let point = NSPoint(x: 0, y: max(0, scroll.contentView.bounds.minY - text.textContainerInset.height))
        let glyph = min(glyphCount - 1, layout.glyphIndex(for: point, in: container))
        return max(0, min((text.string as NSString).length - 1, layout.characterIndexForGlyph(at: glyph)))
    }

    func restore(_ character: Int) {
        flushPendingPagination()
        if mode == .paged { showPage(containing: character); return }
        guard let layout = text.layoutManager, let container = text.textContainer, !text.string.isEmpty else { return }
        let wasChanging = changing; changing = true
        let index = max(0, min(character, (text.string as NSString).length - 1))
        layout.ensureLayout(for: container)
        let glyphCount = layout.numberOfGlyphs
        guard glyphCount > 0 else {
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            anchor = index
            changing = wasChanging
            invalidateVisibleTextTop()
            return
        }
        let glyph = min(glyphCount - 1, layout.glyphIndexForCharacter(at: index))
        let rect = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let y = max(0, min(rect.minY + text.textContainerInset.height, max(0, text.frame.height - scroll.contentSize.height)))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: index == 0 ? 0 : y)); scroll.reflectScrolledClipView(scroll.contentView)
        anchor = index; changing = wasChanging
        invalidateVisibleTextTop()
    }

    // Return true only at a chapter boundary. A short final page is never backfilled.
    func page(_ direction: Int) -> Bool {
        flushPendingPagination()
        if mode == .paged {
            let next = pageIndex + direction
            guard pageRanges.indices.contains(next) else { return true }
            pageIndex = next; showCurrentPage(); didScroll?(anchor); return false
        }
        let y = scroll.contentView.bounds.minY, maxY = max(0, text.frame.height - scroll.contentSize.height)
        if direction > 0 && y >= maxY - 1 { return true }
        if direction < 0 && y <= 1 { return true }
        let next = min(maxY, max(0, y + CGFloat(direction) * scroll.contentSize.height))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: next)); scroll.reflectScrolledClipView(scroll.contentView)
        let current = visibleCharacter(); anchor = current; invalidateVisibleTextTop(); didScroll?(current); return false
    }

    func goToEnd() {
        flushPendingPagination()
        if mode == .paged { pageIndex = max(0, pageRanges.count - 1); showCurrentPage(); didScroll?(anchor); return }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, text.frame.height - scroll.contentSize.height)))
        scroll.reflectScrolledClipView(scroll.contentView); let current = visibleCharacter(); anchor = current; invalidateVisibleTextTop(); didScroll?(current)
    }
}

private struct ReaderLayoutInputs: Equatable {
    var text: String
    var fontSize: CGFloat
    var stealth: Bool
    var fontName: String
    var lineHeight: Double
    var paragraphSpacing: Double
    var margin: Double
    var mode: ReadingMode

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.fontSize == rhs.fontSize && lhs.stealth == rhs.stealth && lhs.fontName == rhs.fontName
            && lhs.lineHeight == rhs.lineHeight && lhs.paragraphSpacing == rhs.paragraphSpacing
            && lhs.margin == rhs.margin && lhs.mode == rhs.mode
            // Swift String equality folds canonically equivalent spellings; the reader
            // must preserve the exact source sequence and its UTF-16 reading offsets.
            && sameSource(lhs.text, rhs.text)
    }
    private static func sameSource(_ lhs: String, _ rhs: String) -> Bool {
        var left = lhs, right = rhs
        return left.withUTF8 { a in
            right.withUTF8 { b in
                guard a.count == b.count else { return false }
                return a.isEmpty || memcmp(a.baseAddress!, b.baseAddress!, a.count) == 0
            }
        }
    }
}
