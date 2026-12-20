import AppKit
import ApplicationServices
import MudsUI
import ReaderCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor final class ReaderApp: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSMenuItemValidation {
    static let fallbackShortVersion = "1.4.4"

    var window: NSWindow!
    var mini: StealthWindow!
    let normalSurface = ReaderSurface(frame: .zero), miniSurface = ReaderSurface(frame: .zero)
    let table = ChapterTable(), search = ReaderSearchField(), bookPicker = NSPopUpButton()
    let titleLabel = NSTextField(labelWithString: "Mread"), subtitleLabel = NSTextField(labelWithString: "")
    let progressLabel = NSTextField(labelWithString: ""), chapterLabel = NSTextField(labelWithString: "")
    var state = LibraryState(), currentChapter = 0, filtered: [Int] = []
    var currentText = "" {
        didSet { chapterLength = max(1, currentText.utf16.count) }
    }
    private var chapterLength = 1
    var isStealth = false, importing = false, rendering = false
    var restoringWindows = true
    var settings: NSPanel?, statusItem: NSStatusItem!
    nonisolated(unsafe) var saveWork: DispatchWorkItem?
    let support: URL
    private(set) var libraryLoaded = false
    private(set) var displayedBookID: String?
    let persistence: LibraryPersistence
    let chapterCache = ChapterTextCache()
    let chapterLoader: @Sendable (Book, Int) throws -> String
    let bookImporter: @Sendable (URL, URL) throws -> (book: Book, text: String)
    var accessibilityTrustedProvider: () -> Bool = { ArrowVisibilityShortcut.isAccessibilityTrusted }
    var errorHandler: ((Error) -> Void)?
    var terminationReply: ((Bool) -> Void)?
    var terminating = false
    var chapterGeneration: UInt64 = 0, readingIntentGeneration: UInt64 = 0
    var requestedChapter: ChapterLoadRequest?, pendingChapter: ChapterLoadRequest?
    var chapterTask: Task<Void, Never>?, chapterReadTask: Task<Result<String, Error>, Never>?
    var importBatches: [ImportBatch] = []
    var importTask: Task<Void, Never>?
    var importsReady = false

    var stateURL: URL { support.appendingPathComponent("library.json") }
    var book: Book? { state.books.first { $0.id == state.selectedBook } }
    var active: ReaderSurface { isStealth ? miniSurface : normalSurface }
    var canNavigateReader: Bool { !NSApp.isHidden && (isStealth ? mini : window)?.isVisible == true && !active.visuallyHidden }
    var readerHasKeyboardFocus: Bool { acceptsPageKeys(in: NSApp.keyWindow) }
    func acceptsPageKeys(in keyWindow: NSWindow?) -> Bool {
        canNavigateReader && keyWindow === (isStealth ? mini : window) && keyWindow?.firstResponder === active.text
    }

    let settingsModel = ReaderSettingsModel()
    var settingsHostController: NSHostingController<SettingsPanelView>?
    var emptyStateHostController: NSHostingController<ReaderEmptyStateView>?
    var emptyStateView: NSView?
    var contentPanel: NSView!
    var topHairline: NSView?
    var prevPageButton: NSButton?
    var nextPageButton: NSButton?
    var sidebarEmptyLabel: NSTextField?
    var settingsTab = 0
    var settingsSection = 0
    let normalDim = DimmingOverlay()
    let contrast = BackgroundContrast()
    let visibilityShortcut = ArrowVisibilityShortcut()
    var lastBackgroundSample: BackgroundSample?
    var sidebarWidth: NSLayoutConstraint?
    var sidebarToggleLeading: NSLayoutConstraint?
    var hoverToolbar: HoverToolbar?
    var chapterPicker: ChapterPicker?
    nonisolated(unsafe) var appearanceObservation: NSKeyValueObservation?
    nonisolated(unsafe) private var typographyRenderWork: DispatchWorkItem?
    var dark: Bool { state.preferences.theme == "dark" || (state.preferences.theme == "system" && NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua) }

    static func displayTitle(for book: Book) -> String {
        let trimmed = book.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未命名书籍" : trimmed
    }

    static func defaultSubtitle(for book: Book) -> String {
        let author = book.author.trimmingCharacters(in: .whitespacesAndNewlines)
        let chaptersText = "\(book.chapters.count) 节"
        return author.isEmpty ? chaptersText : "\(author)  ·  \(chaptersText)"
    }

    static func clampedChapter(_ chapter: Int, in book: Book) -> Int? {
        guard !book.chapters.isEmpty else { return nil }
        return max(0, min(chapter, book.chapters.count - 1))
    }

    func resolvedInitialStealthMode(defaults: UserDefaults = .standard) -> Bool {
        book != nil && defaults.bool(forKey: "StealthMode")
    }

    override convenience init() {
        self.init(support: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MudsReader"))
    }

    init(
        support: URL,
        chapterLoader: @escaping @Sendable (Book, Int) throws -> String = { try $0.text(at: $1) },
        bookImporter: @escaping @Sendable (URL, URL) throws -> (book: Book, text: String) = { try EPUB.importBookWithOpeningText(from: $0, library: $1) },
        libraryWriter: @escaping LibraryPersistence.Writer = { try $0.save(to: $1) }
    ) {
        self.support = support
        self.chapterLoader = chapterLoader
        self.bookImporter = bookImporter
        self.persistence = LibraryPersistence(url: support.appendingPathComponent("library.json"), writer: libraryWriter)
        super.init()
        configureSettingsModel()
        persistence.onError = { [weak self] in self?.showError($0) }
        contrast.onSample = { [weak self] sample in self?.lastBackgroundSample = sample; self?.applyContrast() }
        contrast.onStatus = { [weak self] status in
            // A transient screenshot failure must not replace a correct color with the
            // theme color (white-on-white in dark mode). Keep the last valid sample.
            if status == .idle || status == .needsPermission {
                self?.lastBackgroundSample = nil
                self?.miniSurface.applyBackgroundSample(nil)
                self?.miniSurface.applyAdaptiveColor(nil)
                self?.syncHoverToolbar()
            }
            self?.refreshContrastStatus()
        }
    }

    deinit {
        saveWork?.cancel()
        typographyRenderWork?.cancel()
        appearanceObservation?.invalidate()
    }

    func loadLibrary() throws {
        libraryLoaded = false
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let loaded = FileManager.default.fileExists(atPath: stateURL.path) ? try LibraryState.load(from: stateURL) : LibraryState()
        state = loaded
        if FileManager.default.fileExists(atPath: stateURL.path) { persistence.setBaseline(loaded) }
        libraryLoaded = true
    }

    /// Loads library.json, quarantining a corrupt file to `library.json.corrupt.<timestamp>`
    /// and initializing a clean LibraryState instead of terminating the app.
    @discardableResult
    func loadLibraryWithRecovery(now: Date = Date()) -> URL? {
        do {
            try loadLibrary()
            return nil
        } catch {
            let fm = FileManager.default
            guard fm.fileExists(atPath: stateURL.path) else {
                showError(error)
                return nil
            }
            let stamp = Self.quarantineTimestamp(from: now)
            var candidate = support.appendingPathComponent("library.json.corrupt.\(stamp)")
            var suffix = 1
            while fm.fileExists(atPath: candidate.path) {
                candidate = support.appendingPathComponent("library.json.corrupt.\(stamp)-\(suffix)")
                suffix += 1
            }
            do {
                try fm.moveItem(at: stateURL, to: candidate)
                state = LibraryState()
                libraryLoaded = true
                showError(ReaderError.invalid("书库记录损坏，已备份至 \(candidate.lastPathComponent) 并恢复为空白书架。"))
                return candidate
            } catch {
                libraryLoaded = false
                showError(error)
                return nil
            }
        }
    }

    private static func quarantineTimestamp(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = loadLibraryWithRecovery()
        if !libraryLoaded { rejectPendingImports() }
        applyAppearance(); buildMenus(); buildWindow(); buildMini(); applyAppearance(); restoringWindows = false; refreshLibrary()
        isStealth = resolvedInitialStealthMode()
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.applyAppearance()
                self.render(character: self.active.visibleCharacter())
                self.refreshVisibleSettings(structureChanged: true)
            }
        }
        if let book, let chapter = Self.clampedChapter((state.positions[book.id] ?? ReadingPosition()).chapter, in: book) {
            let position = state.positions[book.id] ?? ReadingPosition()
            openBook(book, chapter: chapter, position: position, userInitiated: false)
        }
        revealReader(highlight: true, userInitiated: false)
        if libraryLoaded {
            importsReady = true
            startPendingImports()
        }
        visibilityShortcut.toggle = { [weak self] in
            guard let self else { return }
            let target = self.isStealth ? self.mini : self.window
            if target?.isVisible == true && !self.active.visuallyHidden { self.hideReader() }
            else { self.revealReader(highlight: false) }
        }
        visibilityShortcut.isEnabled = { [weak self] in self?.interactionOption("ArrowVisibilityEnabled") ?? false }
        visibilityShortcut.canNavigate = { [weak self] in self?.readerHasKeyboardFocus ?? false }
        visibilityShortcut.start()
        if let i = CommandLine.arguments.firstIndex(of: "--import"), CommandLine.arguments.count > i + 1 { importURL(URL(fileURLWithPath: CommandLine.arguments[i + 1])) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showReader(); return true }
    func applicationDidBecomeActive(_ notification: Notification) {
        if settings?.isVisible == true {
            refreshVisibleSettings(structureChanged: settingsSection == 3)
        }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard libraryLoaded else { return .terminateNow }
        guard !terminating else { return .terminateLater }
        terminating = true; invalidateReadingIntent(); recordPosition(); saveWork?.cancel(); saveWork = nil; typographyRenderWork?.cancel(); typographyRenderWork = nil
        Task { [self] in
            await importTask?.value
            while true {
                recordPosition()
                let snapshot = state
                if case .failure(let error) = await persistence.flush(snapshot, retryFailed: true) {
                    terminating = false; showError(error); replyToTermination(false); return
                }
                if snapshot == state { replyToTermination(true); return }
            }
        }
        return .terminateLater
    }
    func replyToTermination(_ accepted: Bool) { if let terminationReply { terminationReply(accepted) } else { NSApp.reply(toApplicationShouldTerminate: accepted) } }
    func applicationWillTerminate(_ notification: Notification) {
        saveWork?.cancel(); saveWork = nil
        typographyRenderWork?.cancel(); typographyRenderWork = nil
        appearanceObservation?.invalidate(); appearanceObservation = nil
        visibilityShortcut.stop(); hoverToolbar?.stop(); chapterPicker?.close(); contrast.stop(); invalidateReadingIntent()
    }
    func windowWillClose(_ notification: Notification) {
        if let closed = notification.object as? NSWindow, closed === window || closed === mini { invalidateReadingIntent() }
        recordPosition(); persist()
    }
    func windowDidMove(_ notification: Notification) {
        if !restoringWindows, (notification.object as? NSWindow) === mini {
            mini.saveFrame(usingName: "StealthReaderWindow"); syncContrast(); syncHoverToolbar()
        }
    }
    func windowDidResize(_ notification: Notification) {
        if !restoringWindows, (notification.object as? NSWindow) === mini {
            mini.saveFrame(usingName: "StealthReaderWindow"); syncContrast(); syncHoverToolbar()
        }
        updateProgress()
    }
    func applicationDidHide(_ notification: Notification) {
        invalidateReadingIntent(); contrast.stop(); hoverToolbar?.stop(); miniSurface.interaction.setHoverTracking(false); chapterPicker?.close()
    }
    func applicationDidUnhide(_ notification: Notification) { syncContrast(); syncHoverToolbar() }
    func windowDidResignKey(_ notification: Notification) {
        miniSurface.interaction.cancelInteractiveResize()
        recordPosition(); persist()
    }
    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        importURLs(filenames.map { URL(fileURLWithPath: $0) }) { succeeded in sender.reply(toOpenOrPrint: succeeded ? .success : .failure) }
    }
    func makeItem(_ title: String, _ action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key); item.target = self; item.keyEquivalentModifierMask = modifiers; return item
    }
    func buildMenus() {
        let main = NSMenu()
        let appMenu = NSMenu(); appMenu.addItem(makeItem("关于 Mread", #selector(about))); appMenu.addItem(.separator())
        appMenu.addItem(makeItem("阅读设置…", #selector(showSettings), key: ",")); appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "隐藏 Mread", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")); appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "退出 Mread", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        let appItem = NSMenuItem(); appItem.submenu = appMenu; main.addItem(appItem)
        let fileMenu = NSMenu(title: "文件"); fileMenu.addItem(makeItem("导入 EPUB…", #selector(importBook), key: "o")); fileMenu.addItem(makeItem("从 Apple Books 导入…", #selector(importFromBooks))); fileMenu.addItem(.separator()); fileMenu.addItem(makeItem("显示阅读器", #selector(showReader))); fileMenu.addItem(makeItem("关闭窗口", #selector(closeWindow), key: "w"))
        let file = NSMenuItem(); file.submenu = fileMenu; main.addItem(file)
        let editMenu = NSMenu(title: "编辑")
        for (title, action, key) in [("剪切", #selector(NSText.cut(_:)), "x"), ("复制", #selector(NSText.copy(_:)), "c"), ("粘贴", #selector(NSText.paste(_:)), "v"), ("全选", #selector(NSText.selectAll(_:)), "a")] {
            editMenu.addItem(NSMenuItem(title: title, action: action, keyEquivalent: key))
        }
        let edit = NSMenuItem(); edit.submenu = editMenu; main.addItem(edit)
        let reading = NSMenu(title: "阅读"); reading.addItem(makeItem("切换摸鱼模式", #selector(toggleStealth), key: "m", modifiers: [.command, .shift])); reading.addItem(makeItem("上一页", #selector(previousPage), key: String(UnicodeScalar(NSLeftArrowFunctionKey)!), modifiers: [])); reading.addItem(makeItem("下一页", #selector(nextPage), key: String(UnicodeScalar(NSRightArrowFunctionKey)!), modifiers: [])); reading.addItem(.separator()); reading.addItem(makeItem("上一章", #selector(previousChapter), key: "[")); reading.addItem(makeItem("下一章", #selector(nextChapter), key: "]")); reading.addItem(makeItem("搜索目录", #selector(focusSearch), key: "f")); reading.addItem(.separator()); reading.addItem(makeItem("放大文字", #selector(larger), key: "=")); reading.addItem(makeItem("缩小文字", #selector(smaller), key: "-"))
        let plus = makeItem("放大文字", #selector(larger), key: "+"); plus.isHidden = true; plus.allowsKeyEquivalentWhenHidden = true; reading.addItem(plus)
        reading.addItem(.separator())
        reading.addItem(makeItem("切换翻页 / 滚动", #selector(toggleReadingMode), key: "p", modifiers: [.command, .shift]))
        reading.addItem(makeItem("提高亮度", #selector(brighter), key: String(UnicodeScalar(NSUpArrowFunctionKey)!), modifiers: [.command, .option]))
        reading.addItem(makeItem("降低亮度", #selector(dimmer), key: String(UnicodeScalar(NSDownArrowFunctionKey)!), modifiers: [.command, .option]))
        reading.addItem(makeItem("小窗更透明", #selector(moreTransparent), key: String(UnicodeScalar(NSRightArrowFunctionKey)!), modifiers: [.command, .option]))
        reading.addItem(makeItem("小窗更不透明", #selector(lessTransparent), key: String(UnicodeScalar(NSLeftArrowFunctionKey)!), modifiers: [.command, .option]))
        let read = NSMenuItem(); read.submenu = reading; main.addItem(read); NSApp.mainMenu = main
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "book.closed", accessibilityDescription: "Mread")
        statusItem.button?.target = self; statusItem.button?.action = #selector(statusItemClicked)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }
    @objc func statusItemClicked() {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp, let button = statusItem.button {
            NSMenu.popUpContextMenu(contextMenu(includeQuit: true), with: event, for: button)
        } else { showReader() }
    }
    func contextMenu(includeQuit: Bool = true) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(makeItem("显示阅读器", #selector(showReader)))
        if contrast.status == .needsPermission {
            menu.addItem(makeItem("自动文字需要屏幕授权…", #selector(requestScreenPermission)))
        }
        menu.addItem(makeItem("切换摸鱼模式 ⇧⌘M", #selector(toggleStealth)))
        menu.addItem(makeItem("阅读设置… ⌘,", #selector(showSettings)))
        menu.addItem(.separator())
        menu.addItem(makeItem("上一章", #selector(previousChapter)))
        menu.addItem(makeItem("下一章", #selector(nextChapter)))
        menu.addItem(.separator())
        menu.addItem(makeItem("隐藏窗口 Esc", #selector(hideReader)))
        if includeQuit {
            menu.addItem(.separator())
            menu.addItem(NSMenuItem(title: "退出 Mread", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        }
        return menu
    }
    func button(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
        ReaderIconButton(symbol: symbol, label: label, target: self, action: action)
    }
    func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1020, height: 740), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Mread"; window.titlebarAppearsTransparent = true; window.titleVisibility = .hidden
        window.minSize = NSSize(width: 720, height: 460); window.isReleasedWhenClosed = false; window.delegate = self
        window.setFrameAutosaveName("MainReaderWindow"); if !window.setFrameUsingName("MainReaderWindow") { window.center() }
        let root = NSView(); root.wantsLayer = true; root.layer?.backgroundColor = ReaderPalette.cgColor(MUTokens.AppKit.bg, dark: dark); window.contentView = root
        let sidebar = NSVisualEffectView(); sidebar.material = .sidebar; sidebar.blendingMode = .behindWindow; sidebar.state = .active
        let content = NSView(); contentPanel = content; content.wantsLayer = true; content.layer?.backgroundColor = ReaderPalette.cgColor(MUTokens.AppKit.bg, dark: dark)
        for view in [sidebar, content] { view.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(view) }
        NSLayoutConstraint.activate([
            sidebar.widthAnchor.constraint(equalToConstant: 238), sidebar.topAnchor.constraint(equalTo: root.topAnchor), sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor), content.trailingAnchor.constraint(equalTo: root.trailingAnchor), content.topAnchor.constraint(equalTo: root.topAnchor), content.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        let sidebarVisible = UserDefaults.standard.bool(forKey: "SidebarVisible")
        sidebarWidth = sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: sidebarVisible ? 0 : -238); sidebarWidth?.isActive = true
        sidebar.clipsToBounds = true
        let brand = NSTextField(labelWithString: "Mread"); brand.font = .systemFont(ofSize: 18, weight: .semibold); brand.textColor = MUTokens.AppKit.ink
        let local = NSTextField(labelWithString: "我的书架"); local.font = .systemFont(ofSize: 11, weight: .medium); local.textColor = MUTokens.AppKit.ink4
        bookPicker.target = self; bookPicker.action = #selector(selectBook); bookPicker.setAccessibilityLabel("我的书架")
        search.placeholderString = "搜索章节或输入 #序号"; search.delegate = self; search.setAccessibilityLabel("搜索章节")
        let importButton = ReaderPillButton(title: "导入书籍", symbol: "plus", accessibilityLabel: "导入书籍 ⌘O", target: self, action: #selector(importBook))
        let tableScroll = NSScrollView(); tableScroll.documentView = table; tableScroll.hasVerticalScroller = true; tableScroll.autohidesScrollers = true; tableScroll.drawsBackground = false
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("chapter")); column.width = 207; table.addTableColumn(column); table.headerView = nil; table.backgroundColor = .clear; table.rowHeight = 34; table.style = .sourceList; table.delegate = self; table.dataSource = self; table.target = self; table.action = #selector(selectChapter); table.setAccessibilityLabel("章节目录")
        let emptyFilter = NSTextField(labelWithString: "无匹配章节")
        emptyFilter.font = .systemFont(ofSize: 12)
        emptyFilter.textColor = MUTokens.AppKit.ink3
        emptyFilter.alignment = .center
        emptyFilter.isHidden = true
        sidebarEmptyLabel = emptyFilter
        for v in [brand, local, bookPicker, search, tableScroll, emptyFilter, importButton] { v.translatesAutoresizingMaskIntoConstraints = false; sidebar.addSubview(v) }
        NSLayoutConstraint.activate([
            brand.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 52), brand.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 22),
            local.topAnchor.constraint(equalTo: brand.bottomAnchor, constant: 23), local.leadingAnchor.constraint(equalTo: brand.leadingAnchor),
            bookPicker.topAnchor.constraint(equalTo: local.bottomAnchor, constant: 8), bookPicker.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 16), bookPicker.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -16),
            search.topAnchor.constraint(equalTo: bookPicker.bottomAnchor, constant: 18), search.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 18), search.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -18),
            tableScroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 14), tableScroll.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 8), tableScroll.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -8), tableScroll.bottomAnchor.constraint(equalTo: importButton.topAnchor, constant: -14),
            emptyFilter.centerXAnchor.constraint(equalTo: tableScroll.centerXAnchor), emptyFilter.centerYAnchor.constraint(equalTo: tableScroll.centerYAnchor),
            importButton.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -18), importButton.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 18), importButton.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -18)
        ])
        titleLabel.font = .systemFont(ofSize: 15, weight: .medium); titleLabel.textColor = MUTokens.AppKit.ink; titleLabel.lineBreakMode = .byTruncatingTail; titleLabel.maximumNumberOfLines = 1; titleLabel.alignment = .center; titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.font = .systemFont(ofSize: 11.5); subtitleLabel.textColor = MUTokens.AppKit.ink3; subtitleLabel.lineBreakMode = .byTruncatingTail; subtitleLabel.maximumNumberOfLines = 1; subtitleLabel.alignment = .center; subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        chapterLabel.font = .systemFont(ofSize: 12, weight: .medium); chapterLabel.textColor = MUTokens.AppKit.ink3; chapterLabel.lineBreakMode = .byTruncatingTail
        progressLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular); progressLabel.textColor = MUTokens.AppKit.ink4
        table.activateSelection = { [weak self] in self?.selectChapter() }
        table.onCancel = { [weak self] in
            guard let self else { return }
            self.window.makeFirstResponder(self.active.text)
        }
        let sidebarToggle = button("sidebar.left", "书架与目录", #selector(toggleSidebar)), mode = button("rectangle.compress.vertical", "摸鱼模式 ⇧⌘M", #selector(toggleStealth)), settings = button("textformat.size", "阅读设置 ⌘,", #selector(showSettings)), prev = button("chevron.left", "上一页 ←", #selector(previousPage)), next = button("chevron.right", "下一页 →", #selector(nextPage))
        prevPageButton = prev
        nextPageButton = next
        let hairline = NSView(); hairline.wantsLayer = true; hairline.layer?.backgroundColor = ReaderPalette.cgColor(MUTokens.AppKit.edge, dark: dark); topHairline = hairline

        let emptyHost = NSHostingController(rootView: ReaderEmptyStateView(
            onImport: { [weak self] in self?.importBook() },
            onImportFromBooks: { [weak self] in self?.importFromBooks() }
        ))
        emptyStateHostController = emptyHost
        let emptyView = emptyHost.view
        emptyView.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView = emptyView

        for v in [titleLabel, subtitleLabel, chapterLabel, progressLabel, sidebarToggle, mode, settings, prev, next, hairline, normalSurface, emptyView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        let toggleLeading = sidebarToggle.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: sidebarVisible ? 20 : 78)
        sidebarToggleLeading = toggleLeading
        let titleCenter = titleLabel.centerXAnchor.constraint(equalTo: content.centerXAnchor)
        titleCenter.priority = .defaultHigh
        let subtitleCenter = subtitleLabel.centerXAnchor.constraint(equalTo: titleLabel.centerXAnchor)
        subtitleCenter.priority = .defaultHigh
        NSLayoutConstraint.activate([
            toggleLeading, sidebarToggle.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            titleCenter, titleLabel.topAnchor.constraint(equalTo: content.topAnchor, constant: 28),
            titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: sidebarToggle.trailingAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: settings.leadingAnchor, constant: -16),
            subtitleCenter, subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 6),
            subtitleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor, constant: 52),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -52),
            mode.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -32), mode.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            settings.trailingAnchor.constraint(equalTo: mode.leadingAnchor, constant: -8), settings.centerYAnchor.constraint(equalTo: mode.centerYAnchor),
            hairline.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 52), hairline.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -52), hairline.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 14), hairline.heightAnchor.constraint(equalToConstant: 1),
            normalSurface.topAnchor.constraint(equalTo: hairline.bottomAnchor, constant: 3), normalSurface.leadingAnchor.constraint(equalTo: content.leadingAnchor), normalSurface.trailingAnchor.constraint(equalTo: content.trailingAnchor), normalSurface.bottomAnchor.constraint(equalTo: chapterLabel.topAnchor, constant: -16),
            emptyView.topAnchor.constraint(equalTo: hairline.bottomAnchor, constant: 3), emptyView.leadingAnchor.constraint(equalTo: content.leadingAnchor), emptyView.trailingAnchor.constraint(equalTo: content.trailingAnchor), emptyView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            chapterLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 52), chapterLabel.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -23), chapterLabel.trailingAnchor.constraint(lessThanOrEqualTo: progressLabel.leadingAnchor, constant: -16),
            next.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -27), next.centerYAnchor.constraint(equalTo: chapterLabel.centerYAnchor),
            prev.trailingAnchor.constraint(equalTo: next.leadingAnchor, constant: -2), prev.centerYAnchor.constraint(equalTo: chapterLabel.centerYAnchor),
            progressLabel.trailingAnchor.constraint(equalTo: prev.leadingAnchor, constant: -16), progressLabel.centerYAnchor.constraint(equalTo: chapterLabel.centerYAnchor)
        ])
        configure(normalSurface)
        normalDim.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(normalDim)
        normalDim.setAccessibilityElement(false)
        NSLayoutConstraint.activate([normalDim.leadingAnchor.constraint(equalTo: root.leadingAnchor), normalDim.trailingAnchor.constraint(equalTo: root.trailingAnchor), normalDim.topAnchor.constraint(equalTo: root.topAnchor), normalDim.bottomAnchor.constraint(equalTo: root.bottomAnchor)])
    }
    @objc func toggleSidebar() {
        let show = (sidebarWidth?.constant ?? -238) != 0
        sidebarWidth?.constant = show ? 0 : -238
        sidebarToggleLeading?.constant = show ? 20 : 78
        UserDefaults.standard.set(show, forKey: "SidebarVisible")
        window.contentView?.layoutSubtreeIfNeeded()
    }
    func buildMini() {
        mini = StealthWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 150), styleMask: [.borderless], backing: .buffered, defer: false)
        mini.title = "Mread · 摸鱼"; mini.minSize = NSSize(width: 160, height: 64); mini.isReleasedWhenClosed = false; mini.delegate = self
        mini.hasShadow = false; mini.isOpaque = false; mini.backgroundColor = .clear
        mini.level = state.preferences.floating ? .floating : .normal
        mini.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        mini.contentView = miniSurface; mini.setFrameAutosaveName("StealthReaderWindow"); if !mini.restoreSavedGeometry(named: "StealthReaderWindow") { mini.center() }; configure(miniSurface)
        miniSurface.toggleVisualVisibility = { [weak self] in
            guard let self, self.interactionOption("DoubleClickVisibilityEnabled") else { return }; self.toggleVisualHidden()
        }
        miniSurface.interaction.onPointerActivity = { [weak self] in
            self?.hoverToolbar?.refresh()
        }
        hoverToolbar = HoverToolbar(reader: mini)
        hoverToolbar?.usesExternalPointerDriver = true
        hoverToolbar?.textTop = { [weak self] in self?.miniSurface.visibleTextTopOnScreen() }
        hoverToolbar?.onContents = { [weak self] in self?.showChapterPicker() }
        hoverToolbar?.onSettings = { [weak self] in self?.showSettings() }
        hoverToolbar?.onPin = { [weak self] in self?.togglePin() }
    }
    func configure(_ surface: ReaderSurface) {
        surface.scroll.canNavigate = { [weak self] in self?.canNavigateReader ?? false }
        surface.text.turnPage = { [weak self] in self?.turnPage($0) }
        surface.text.hideReader = { [weak self] in self?.hideReader() }
        surface.text.contextMenuProvider = { [weak self] in self?.contextMenu(includeQuit: self?.isStealth ?? false) }
        surface.didScroll = { [weak self, weak surface] character in
            guard let self, !self.rendering, self.active === surface else { return }
            self.recordPosition(character: character)
            self.updateProgress(character: character)
            self.scheduleSave()
        }
    }
    func refreshLibrary() {
        bookPicker.removeAllItems()
        if state.books.isEmpty { bookPicker.addItem(withTitle: "尚未导入书籍"); bookPicker.isEnabled = false }
        else {
            bookPicker.isEnabled = true
            let menu = NSMenu(); menu.autoenablesItems = false
            for book in state.books { let item = NSMenuItem(title: Self.displayTitle(for: book), action: nil, keyEquivalent: ""); item.representedObject = book.id; menu.addItem(item) }
            bookPicker.menu = menu
            if let item = menu.items.first(where: { ($0.representedObject as? String) == state.selectedBook }) { bookPicker.select(item) }
        }
        let hasBook = book != nil
        emptyStateView?.isHidden = hasBook
        normalSurface.isHidden = !hasBook
        topHairline?.isHidden = !hasBook
        prevPageButton?.isHidden = !hasBook
        nextPageButton?.isHidden = !hasBook
        chapterLabel.isHidden = !hasBook
        progressLabel.isHidden = !hasBook
        if let book {
            titleLabel.stringValue = Self.displayTitle(for: book)
            subtitleLabel.stringValue = Self.defaultSubtitle(for: book)
        } else {
            titleLabel.stringValue = "Mread"
            subtitleLabel.stringValue = ""
            chapterLabel.stringValue = ""
            progressLabel.stringValue = ""
        }
        filterChapters()
    }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { ReaderRowView() }
    func numberOfRows(in tableView: NSTableView) -> Int { filtered.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let book, filtered.indices.contains(row) else { return nil }
        let id = NSUserInterfaceItemIdentifier("ChapterCell")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? NSTableCellView()
        if cell.textField == nil {
            cell.identifier = id; let field = NSTextField(labelWithString: ""); field.font = .systemFont(ofSize: 12); field.lineBreakMode = .byTruncatingTail; field.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(field); cell.textField = field
            NSLayoutConstraint.activate([field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8), field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6), field.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        }
        cell.textField?.textColor = MUTokens.AppKit.ink; cell.textField?.stringValue = book.chapters[filtered[row]].title; cell.toolTip = cell.textField?.stringValue
        return cell
    }
    func controlTextDidChange(_ obj: Notification) { filterChapters() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === search else { return false }
        if commandSelector == #selector(NSResponder.moveDown(_:)) {
            if table.selectedRow < 0, !filtered.isEmpty { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
            window.makeFirstResponder(table); return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) { selectChapter(); return true }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) { window.makeFirstResponder(active.text); return true }
        return false
    }
    func filterChapters() {
        filtered = book?.chapters.matchingChapterIndices(search.stringValue) ?? []
        table.reloadData(); selectCurrentRow()
        sidebarEmptyLabel?.isHidden = book == nil || !filtered.isEmpty
    }
    func selectCurrentRow() {
        guard !filtered.isEmpty else { table.deselectAll(nil); return }
        let row = filtered.firstIndex(of: currentChapter) ?? 0
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false); table.scrollRowToVisible(row)
    }
    @objc func selectChapter() { guard filtered.indices.contains(table.selectedRow) else { return }; openChapter(filtered[table.selectedRow]) }
    @objc func selectBook() {
        guard let id = bookPicker.selectedItem?.representedObject as? String,
              let target = state.books.first(where: { $0.id == id }) else { return }
        let position = state.positions[target.id] ?? ReadingPosition()
        guard let chapter = Self.clampedChapter(position.chapter, in: target) else {
            showError(ReaderError.invalid("章节不存在"))
            return
        }
        openBook(target, chapter: chapter, position: position)
    }
    func commitChapter(book target: Book, chapter: Int, text: String, character: Int = 0, end: Bool = false, legacyCharacter: Int? = nil, legacyChapter: Int? = nil, migrated: Bool = false, save: Bool = true) {
        recordPosition()
        let changedBook = displayedBookID != target.id
        rendering = true
        state.selectedBook = target.id; displayedBookID = target.id
        currentChapter = chapter; currentText = text.isEmpty ? "本节没有文字内容" : text
        if changedBook { chapterPicker?.close(); refreshLibrary() } else { selectCurrentRow() }
        render(character: character); if end { active.goToEnd() }
        state.positions[target.id] = ReadingPosition(chapter: chapter, character: active.visibleCharacter(), legacyCharacter: legacyCharacter ?? state.positions[target.id]?.legacyCharacter, legacyChapter: legacyChapter ?? state.positions[target.id]?.legacyChapter)
        rendering = false; recordPosition(); updateProgress(); if save { persist() }
        subtitleLabel.stringValue = migrated ? "正文排版已更新 · 已保留章节，从章首继续" : Self.defaultSubtitle(for: target)
        if (isStealth ? mini : window)?.isVisible == true, !active.visuallyHidden, !NSApp.isHidden { (isStealth ? mini : window)?.makeFirstResponder(active.text) }
    }
    func openChapter(_ chapter: Int, character: Int = 0, end: Bool = false) {
        guard let target = book, target.chapters.indices.contains(chapter) else { return }
        openBook(target, chapter: chapter, character: character, end: end)
    }
    func render(character: Int) {
        let p = state.preferences
        // Ensure even the largest small-window typography can fit one complete line.
        if isStealth {
            let minHeight = max(64, ceil(p.stealthFontSize * 2.1 * p.stealthLineHeight + 14 + p.stealthParagraphSpacing))
            mini.minSize = NSSize(width: 160, height: minHeight)
            if mini.frame.height < minHeight {
                var frame = mini.frame
                frame.origin.y -= minHeight - frame.height
                frame.size.height = minHeight
                if let visible = mini.screen?.visibleFrame {
                    if frame.minY < visible.minY {
                        frame.origin.y = visible.minY
                    }
                    if frame.maxY > visible.maxY {
                        frame.origin.y = max(visible.minY, visible.maxY - frame.size.height)
                    }
                }
                mini.setFrame(frame, display: true)
            }
        }
        active.display(currentText, fontSize: isStealth ? p.stealthFontSize : p.fontSize, brightness: p.brightness, stealth: isStealth, character: character, dark: dark, fontName: isStealth ? p.stealthFontName : p.fontName, lineHeight: isStealth ? p.stealthLineHeight : p.lineHeight, paragraphSpacing: isStealth ? p.stealthParagraphSpacing : p.paragraphSpacing, margin: p.margin, mode: p.readingMode, backgroundOpacity: p.opacity, textOpacity: p.textOpacity, adaptiveText: p.adaptiveText)
        let bgCGColor = ReaderPalette.cgColor(MUTokens.AppKit.bg, dark: dark)
        contentPanel?.layer?.backgroundColor = bgCGColor
        window?.contentView?.layer?.backgroundColor = bgCGColor
        topHairline?.layer?.backgroundColor = ReaderPalette.cgColor(MUTokens.AppKit.edge, dark: dark)
        mini.alphaValue = 1; mini.level = p.floating ? .floating : .normal
        normalDim.brightness = p.brightness
        applyContrast(); syncContrast(); syncHoverToolbar(); updateProgress()
    }
    private func scheduleTypographyRender() {
        typographyRenderWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.typographyRenderWork = nil
            let anchor = self.active.visibleCharacter()
            self.render(character: anchor)
            self.recordPosition()
        }
        typographyRenderWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.035, execute: work)
    }
    func syncHoverToolbar() {
        guard mini != nil else { return }
        miniSurface.interaction.setHoverTracking(isStealth && mini.isVisible && !NSApp.isHidden)
        hoverToolbar?.update(
            enabled: isStealth && mini.isVisible && !miniSurface.visuallyHidden && !NSApp.isHidden,
            pinned: state.preferences.floating,
            tint: miniSurface.foregroundColor,
            fontSize: state.preferences.stealthFontSize,
            showBackdrop: !state.preferences.adaptiveText
        )
    }
    @objc func showChapterPicker() {
        guard let book else { return }
        if !mini.isVisible || miniSurface.visuallyHidden {
            revealReader(highlight: false)
        }
        guard let screen = mini.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        if chapterPicker == nil { chapterPicker = ChapterPicker() }
        let presentedBookID = book.id
        chapterPicker?.onSelect = { [weak self] index in
            guard let self, self.displayedBookID == presentedBookID,
                  self.requestedChapter == nil || self.requestedChapter?.book.id == presentedBookID else { return }
            self.openChapter(index); self.mini.makeKeyAndOrderFront(nil)
        }
        let anchor = hoverToolbar?.panel.isVisible == true ? hoverToolbar!.panel.frame : mini.frame
        chapterPicker?.present(book: book, chapter: currentChapter, near: anchor, screen: screen.visibleFrame)
    }
    func syncContrast() {
        guard mini != nil else { return }
        contrast.update(window: mini, enabled: isStealth && !miniSurface.visuallyHidden && state.preferences.adaptiveText && state.preferences.opacity < 1)
    }
    func applyContrast() {
        let p = state.preferences
        guard p.adaptiveText, p.opacity < 1, let sample = lastBackgroundSample, contrast.status != .needsPermission else { miniSurface.applyBackgroundSample(nil); miniSurface.applyAdaptiveColor(nil); return }
        miniSurface.applyBackgroundSample(sample); syncHoverToolbar(); refreshContrastStatus()
    }
    func refreshContrastStatus() {
        statusItem?.button?.toolTip = contrast.status == .needsPermission ? "Mread：自动文字需要屏幕读取权限" : "Mread · 点击显示，右键打开菜单"
        if settingsModel.contrastStatus != contrast.status {
            settingsModel.contrastStatus = contrast.status
            if settings?.isVisible == true && settingsSection == 2 {
                resizeSettingsPanelToFit()
            }
        }
    }
    @objc func requestScreenPermission() { contrast.requestPermission(); syncContrast() }
    @objc func requestAccessibilityPermission() {
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let trusted = AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
        if !trusted, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        refreshVisibleSettings(structureChanged: true)
    }
    func setAdaptiveText(_ enabled: Bool) {
        guard state.preferences.adaptiveText != enabled else { return }
        state.preferences.adaptiveText = enabled
        if !enabled { lastBackgroundSample = nil; miniSurface.applyBackgroundSample(nil); miniSurface.applyAdaptiveColor(nil) }
        syncContrast(); syncHoverToolbar(); refreshVisibleSettings(structureChanged: true); persist()
    }
    @objc func toggleAdaptive(_ sender: NSButton) { setAdaptiveText(sender.state == .on) }
    @objc func toggleVisualHidden() {
        guard isStealth else { return }
        invalidateReadingIntent(); recordPosition(); miniSurface.setVisualHidden(!miniSurface.visuallyHidden); if miniSurface.visuallyHidden { visibilityShortcut.cancelPending(); chapterPicker?.close() }; syncContrast(); syncHoverToolbar(); persist()
    }
    @objc func togglePin() {
        state.preferences.floating.toggle(); mini.level = state.preferences.floating ? .floating : .normal
        syncHoverToolbar()
        refreshVisibleSettings(); persist()
    }
    func recordPosition(character: Int? = nil) {
        guard !rendering, let book, displayedBookID == book.id else { return }
        state.positions[book.id] = ReadingPosition(chapter: currentChapter, character: character ?? active.visibleCharacter(), legacyCharacter: state.positions[book.id]?.legacyCharacter, legacyChapter: state.positions[book.id]?.legacyChapter)
    }
    func updateProgress(character: Int? = nil) {
        guard let book, displayedBookID == book.id else { return }
        let title = book.chapters[currentChapter].title
        if chapterLabel.stringValue != title { chapterLabel.stringValue = title }
        let fraction = Double(character ?? active.visibleCharacter()) / Double(chapterLength)
        let percent = 100 * (Double(currentChapter) + fraction) / Double(book.chapters.count)
        let page = pModePageLabel
        let progress = page + String(format: "%d / %d  ·  %.1f%%", currentChapter + 1, book.chapters.count, percent)
        if progressLabel.stringValue != progress { progressLabel.stringValue = progress }
    }
    var pModePageLabel: String { state.preferences.readingMode == .paged ? "\(active.pageIndex + 1)/\(max(1, active.pageRanges.count)) 页  ·  " : "" }
    @objc func toggleReadingMode() { setReadingMode(state.preferences.readingMode == .paged ? .scrolling : .paged) }
    func setReadingMode(_ mode: ReadingMode) {
        guard state.preferences.readingMode != mode else { return }
        let character = active.visibleCharacter(); state.preferences.readingMode = mode
        rendering = true; render(character: character); rendering = false
        recordPosition(); updateProgress(); refreshVisibleSettings(); persist()
    }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if [#selector(previousPage), #selector(nextPage)].contains(menuItem.action), !menuItem.keyEquivalent.isEmpty { return readerHasKeyboardFocus }
        if [#selector(previousPage), #selector(nextPage), #selector(previousChapter), #selector(nextChapter)].contains(menuItem.action) { return canNavigateReader }
        if [#selector(importBook), #selector(importFromBooks)].contains(menuItem.action) { return !terminating }
        if [#selector(moreTransparent), #selector(lessTransparent)].contains(menuItem.action) { return isStealth }
        return true
    }
    @objc func brighter() { adjustMini(brightness: 0.05) }
    @objc func dimmer() { adjustMini(brightness: -0.05) }
    @objc func moreTransparent() { adjustMini(transparency: 0.05) }
    @objc func lessTransparent() { adjustMini(transparency: -0.05) }
    func adjustMini(brightness: Double = 0, transparency: Double = 0) {
        guard isStealth || transparency == 0 else { return }
        let character = active.visibleCharacter()
        let previous = state.preferences
        if brightness != 0 { state.preferences.adjustBrightness(by: brightness) }
        if transparency != 0 { state.preferences.adjustTransparency(by: transparency) }
        guard state.preferences != previous else { return }
        render(character: character); refreshVisibleSettings(); scheduleSave()
    }
    func scheduleSave() { saveWork?.cancel(); let work = DispatchWorkItem { [weak self] in self?.persist() }; saveWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work) }
    func persist() { saveWork?.cancel(); saveWork = nil; guard libraryLoaded else { return }; persistence.submit(state) }
    func turnPage(_ direction: Int) {
        guard canNavigateReader, let book = requestedChapter?.book ?? book else { return }
        if requestedChapter != nil || active.page(direction) {
            let next = (requestedChapter?.chapter ?? currentChapter) + direction
            if book.chapters.indices.contains(next) { openBook(book, chapter: next, end: direction < 0) }
        }
    }
    @objc func nextPage() { turnPage(1) }
    @objc func previousPage() { turnPage(-1) }
    @objc func nextChapter() { moveChapter(1) }
    @objc func previousChapter() { moveChapter(-1) }
    func moveChapter(_ delta: Int) {
        guard canNavigateReader, let target = requestedChapter?.book ?? book else { return }
        let chapter = (requestedChapter?.chapter ?? currentChapter) + delta
        guard target.chapters.indices.contains(chapter) else { return }
        openBook(target, chapter: chapter)
    }
    @objc func focusSearch() {
        if !canNavigateReader {
            guard book != nil else { return }
            revealReader(highlight: false)
        }
        if isStealth { showChapterPicker(); return }
        if sidebarWidth?.constant != 0 { toggleSidebar() }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(search)
    }
    @objc func toggleStealth() {
        guard book != nil else { importBook(); return }
        invalidateReadingIntent(); recordPosition(); let character = state.positions[book!.id]?.character ?? 0
        chapterPicker?.close(); miniSurface.setVisualHidden(false); isStealth.toggle(); UserDefaults.standard.set(isStealth, forKey: "StealthMode"); rendering = true; render(character: character); rendering = false
        if isStealth { window.orderOut(nil); mini.makeKeyAndOrderFront(nil); mini.makeFirstResponder(miniSurface.text) }
        else { mini.orderOut(nil); window.makeKeyAndOrderFront(nil); window.makeFirstResponder(normalSurface.text) }
        if settings?.isVisible == true { settingsTab = isStealth ? 1 : 0 }
        updateProgress(); syncContrast(); syncHoverToolbar(); refreshVisibleSettings(structureChanged: true); persist(); NSApp.activate(ignoringOtherApps: true)
    }
    @objc func hideReader() { invalidateReadingIntent(); visibilityShortcut.cancelPending(); active.locator.cancel(); hoverToolbar?.stop(); miniSurface.interaction.setHoverTracking(false); chapterPicker?.close(); contrast.stop(); recordPosition(); persist(); (isStealth ? mini : window)?.orderOut(nil); settings?.orderOut(nil) }
    @objc func closeWindow() { closeReaderWindow(NSApp.keyWindow) }
    func closeReaderWindow(_ keyWindow: NSWindow?) {
        if let settings, keyWindow === settings { settings.performClose(nil); return }
        if let chapterPicker, keyWindow === chapterPicker.panel { chapterPicker.close(); return }
        if let keyWindow, keyWindow !== window, keyWindow !== mini {
            keyWindow.performClose(nil)
            return
        }
        hideReader()
    }
    @objc func showReader() { revealReader(highlight: true) }
    func revealReader(highlight: Bool, userInitiated: Bool = true) {
        if userInitiated { readingIntentGeneration += 1 }
        guard let target = isStealth ? mini : window else { return }
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersection(target.frame).width > 40 && $0.visibleFrame.intersection(target.frame).height > 30 }) { target.center() }
        active.setVisualHidden(false)
        target.makeKeyAndOrderFront(nil); target.makeFirstResponder(active.text)
        NSApp.activate(ignoringOtherApps: true); if highlight && interactionOption("RevealHighlightEnabled") { active.locator.pulse() } else { active.locator.cancel() }; syncContrast(); syncHoverToolbar()
    }
    @objc func larger() { changeFont(1) }
    @objc func smaller() { changeFont(-1) }
    func changeFont(_ delta: Double) {
        let anchor = active.visibleCharacter(), previous = state.preferences
        if isStealth { state.preferences.stealthFontSize = min(20, max(8, state.preferences.stealthFontSize + delta)) } else { state.preferences.fontSize = min(32, max(14, state.preferences.fontSize + delta)) }
        guard state.preferences != previous else { return }
        render(character: anchor); refreshVisibleSettings(); scheduleSave()
    }
    @objc func importBook() { openImportPanel(directory: nil) }
    @objc func importFromBooks() { openImportPanel(directory: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/iCloud~com~apple~iBooks/Documents")) }
    func openImportPanel(directory: URL?) {
        let panel = NSOpenPanel(); panel.title = "导入 EPUB"; panel.allowedContentTypes = [.epub]; panel.allowsMultipleSelection = true; panel.canChooseDirectories = true; panel.treatsFilePackagesAsDirectories = false; panel.directoryURL = directory
        panel.begin { [weak self] response in if response == .OK { self?.importURLs(panel.urls) } }
    }
    func importURL(_ url: URL) { importURLs([url]) }
    var pageColor: NSColor { ReaderPalette.canvas(dark: dark) }
    func applyAppearance() {
        NSApp.appearance = nil
        let appearance: NSAppearance?
        switch state.preferences.theme {
        case "dark": appearance = NSAppearance(named: .darkAqua)
        case "light": appearance = NSAppearance(named: .aqua)
        default: appearance = nil
        }
        window?.appearance = appearance; mini?.appearance = appearance
        let bgCGColor = ReaderPalette.cgColor(MUTokens.AppKit.bg, dark: dark)
        contentPanel?.layer?.backgroundColor = bgCGColor
        window?.contentView?.layer?.backgroundColor = bgCGColor
        topHairline?.layer?.backgroundColor = ReaderPalette.cgColor(MUTokens.AppKit.edge, dark: dark)
    }

    // MARK: - MudsUI SwiftUI Settings Inspector

    private func configureSettingsModel() {
        settingsModel.onSectionChanged = { [weak self] section in
            guard let self, self.settingsSection != section else { return }
            self.settingsSection = section
            self.settingsModel.sync(from: self)
            self.resizeSettingsPanelToFit()
        }
        settingsModel.onTabChanged = { [weak self] tab in
            guard let self, self.settingsTab != tab else { return }
            self.settingsTab = tab
            self.resizeSettingsPanelToFit()
        }
        settingsModel.onFontSelected = { [weak self] name in
            guard let self else { return }
            let character = self.active.visibleCharacter(), previous = self.state.preferences
            if self.settingsTab == 1 { self.state.preferences.stealthFontName = name } else { self.state.preferences.fontName = name }
            guard self.state.preferences != previous else { return }
            if (self.settingsTab == 1) == self.isStealth { self.render(character: character) }
            self.scheduleSave()
        }
        settingsModel.onTypographyValueChanged = { [weak self] tag, value in
            self?.applySliderValue(tag: tag, value: value, debounceTypography: true)
        }
        settingsModel.onAppearanceValueChanged = { [weak self] tag, value in
            self?.applySliderValue(tag: tag, value: value, debounceTypography: false)
        }
        settingsModel.onThemeChanged = { [weak self] theme in
            self?.setTheme(theme)
        }
        settingsModel.onToggleReadingMode = { [weak self] in
            self?.toggleReadingMode()
        }
        settingsModel.onToggleStealth = { [weak self] in
            self?.toggleStealth()
        }
        settingsModel.onToggleFloating = { [weak self] enabled in
            self?.setFloating(enabled)
        }
        settingsModel.onToggleAdaptive = { [weak self] enabled in
            self?.setAdaptiveText(enabled)
        }
        settingsModel.onRequestScreenPermission = { [weak self] in
            self?.requestScreenPermission()
        }
        settingsModel.onRequestAccessibilityPermission = { [weak self] in
            self?.requestAccessibilityPermission()
        }
        settingsModel.onClearTextPreset = { [weak self] in
            self?.clearTextPreset()
        }
        settingsModel.onInteractionOptionChanged = { [weak self] key, enabled in
            self?.setInteractionOption(key, enabled: enabled)
        }
    }

    @objc func showSettings() {
        if settings == nil {
            let panel = DismissablePanel(contentRect: NSRect(x: 0, y: 0, width: SettingsPanelView.panelWidth, height: 380), styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
            panel.title = "Mread"; panel.titlebarAppearsTransparent = true; panel.isReleasedWhenClosed = false; panel.level = .floating
            panel.onCancel = { [weak panel] in panel?.performClose(nil) }
            settings = panel; settingsTab = isStealth ? 1 : 0; rebuildSettings(); panel.center()
        } else if !(settings?.isVisible ?? false) {
            settingsTab = isStealth ? 1 : 0; rebuildSettings()
        }
        settings?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }

    func rebuildSettings() {
        guard let panel = settings else { return }
        settingsModel.sync(from: self)
        if settingsHostController == nil {
            let host = NSHostingController(rootView: SettingsPanelView(model: settingsModel))
            host.sizingOptions = []
            settingsHostController = host
        }
        if let host = settingsHostController, panel.contentView !== host.view {
            panel.contentView = host.view
        }
        resizeSettingsPanelToFit()
    }

    func resizeSettingsPanelToFit() {
        guard let panel = settings, let host = settingsHostController else { return }
        let width = SettingsPanelView.panelWidth
        host.view.layoutSubtreeIfNeeded()
        let fitted = host.sizeThatFits(in: NSSize(width: width, height: 1200))
        let height = max(210, ceil(fitted.height))
        let current = panel.contentRect(forFrameRect: panel.frame).size
        guard abs(current.width - width) > 0.5 || abs(current.height - height) > 0.5 else { return }
        let top = panel.frame.maxY
        panel.setContentSize(NSSize(width: width, height: height))
        panel.setFrameOrigin(NSPoint(x: panel.frame.minX, y: top - panel.frame.height))
    }

    func interactionOption(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) == nil || UserDefaults.standard.bool(forKey: key)
    }

    func setInteractionOption(_ key: String, enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: key)
        if key == "ArrowVisibilityEnabled" {
            if enabled { visibilityShortcut.start() } else { visibilityShortcut.stop() }
        }
        if key == "RevealHighlightEnabled", !enabled {
            active.locator.cancel()
        }
        settingsModel.sync(from: self)
        refreshVisibleSettings(structureChanged: key == "ArrowVisibilityEnabled")
    }

    func setTheme(_ theme: String) {
        guard state.preferences.theme != theme else { return }
        state.preferences.theme = theme
        let character = active.visibleCharacter()
        applyAppearance(); render(character: character); refreshVisibleSettings(structureChanged: true); persist()
    }

    @objc func clearTextPreset() {
        let character = active.visibleCharacter(), previous = state.preferences
        state.preferences.opacity = 0; state.preferences.textOpacity = 1; state.preferences.adaptiveText = true
        guard state.preferences != previous else { return }
        if isStealth { render(character: character) }
        refreshVisibleSettings(structureChanged: true); persist()
    }

    @objc func sliderChanged(_ sender: NSSlider) {
        applySliderValue(tag: sender.tag, value: sender.doubleValue, debounceTypography: false)
    }

    private func applySliderValue(tag: Int, value: Double, debounceTypography: Bool) {
        let anchor = active.visibleCharacter(), previous = state.preferences
        switch tag {
        case 0: state.preferences.fontSize = value
        case 1: state.preferences.stealthFontSize = value
        case 2: state.preferences.brightness = value
        case 3: state.preferences.opacity = 1 - value
        case 4: state.preferences.lineHeight = value
        case 5: state.preferences.stealthLineHeight = value
        case 6: state.preferences.paragraphSpacing = value
        case 7: state.preferences.stealthParagraphSpacing = value
        case 9: state.preferences.textOpacity = 1 - value
        case 8: state.preferences.margin = value
        default: return
        }
        guard state.preferences != previous else { return }
        settingsModel.sync(from: self)
        let affectsActive = tag == 2 || (isStealth ? [1, 3, 5, 7, 9].contains(tag) : [0, 4, 6, 8].contains(tag))
        if affectsActive {
            let isTypographyTag = [0, 1, 4, 5, 6, 7, 8].contains(tag)
            if debounceTypography && isTypographyTag {
                scheduleTypographyRender()
            } else {
                typographyRenderWork?.cancel()
                typographyRenderWork = nil
                render(character: anchor)
                recordPosition()
            }
        }
        scheduleSave()
    }

    func setFloating(_ enabled: Bool) {
        guard state.preferences.floating != enabled else { return }
        state.preferences.floating = enabled
        mini.level = enabled ? .floating : .normal
        syncHoverToolbar(); refreshVisibleSettings(); persist()
    }

    @objc func toggleFloating(_ sender: NSButton) { setFloating(sender.state == .on) }

    static func appVersionInfo(bundle: Bundle = .main) -> (shortVersion: String, buildVersion: String) {
        appVersionInfo(infoDictionary: bundle.infoDictionary)
    }

    static func appVersionInfo(infoDictionary: [String: Any]?) -> (shortVersion: String, buildVersion: String) {
        let short = (infoDictionary?["CFBundleShortVersionString"] as? String)
            .flatMap { $0.isEmpty ? nil : $0 } ?? fallbackShortVersion
        let build = (infoDictionary?["CFBundleVersion"] as? String)
            .flatMap { $0.isEmpty ? nil : $0 } ?? ""
        return (short, build)
    }

    @objc func about() {
        let info = Self.appVersionInfo()
        var options: [NSApplication.AboutPanelOptionKey: Any] = [
            .applicationName: "Mread",
            .applicationVersion: info.shortVersion,
            .credits: NSAttributedString(string: "原生本地阅读器\nEPUB · 无框小窗 · 离线阅读")
        ]
        if !info.buildVersion.isEmpty {
            options[.version] = info.buildVersion
        }
        NSApp.orderFrontStandardAboutPanel(options: options)
    }

    func showError(_ error: Error) {
        if let errorHandler { errorHandler(error); return }
        let alert = NSAlert(); alert.messageText = "无法完成操作"; alert.informativeText = error.localizedDescription; alert.addButton(withTitle: "好"); alert.runModal()
    }
}
