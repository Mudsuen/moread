import AppKit
import XCTest
import ReaderCore
@testable import MudsReader

final class ReaderWorkflowTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at:root) }

    @MainActor func testFailedLibraryLoadNeverWritesDefaultState() throws {
        var invalid = LibraryState()
        invalid.preferences.readingMode = .scrolling
        let invalidMode = String(data:try JSONEncoder().encode(invalid),encoding:.utf8)!.replacingOccurrences(of:"scrolling",with:"unknown")
        for contents in ["{\"books\":[",invalidMode] {
            let app = ReaderApp(support:root)
            let original = Data(contents.utf8)
            try original.write(to:app.stateURL)
            XCTAssertThrowsError(try app.loadLibrary())
            XCTAssertFalse(app.libraryLoaded)
            app.state.preferences.fontSize = 30
            app.windowDidResignKey(Notification(name:NSWindow.didResignKeyNotification))
            app.applicationWillTerminate(Notification(name:NSApplication.willTerminateNotification))
            app.persist()
            XCTAssertEqual(try Data(contentsOf:app.stateURL),original)
        }
    }

    @MainActor func testSuccessfulLoadAndFailedBookSwitchPreserveCommittedSession() async throws {
        _ = NSApplication.shared
        let app = ReaderApp(support:root.appendingPathComponent("library"))
        try app.loadLibrary()
        app.window = NSWindow(contentRect:NSRect(x:100,y:100,width:680,height:400),styleMask:[.titled],backing:.buffered,defer:false)
        app.window.isReleasedWhenClosed = false; app.window.contentView = app.normalSurface
        app.mini = StealthWindow(contentRect:NSRect(x:100,y:100,width:360,height:150),styleMask:[.borderless],backing:.buffered,defer:false)
        app.mini.isReleasedWhenClosed = false; app.mini.contentView = app.miniSurface
        defer { app.window.close(); app.mini.close() }
        let a = try makeBook(name:"A",chapters:10), b = try makeBook(name:"B",chapters:2)
        app.state.books = [a,b]
        var errors: [Error] = []; app.errorHandler = { errors.append($0) }
        app.openBook(a,chapter:9); await app.waitForChapterLoad()
        let text = app.currentText, position = app.state.positions[a.id]
        try FileManager.default.removeItem(at:URL(fileURLWithPath:b.directory).appendingPathComponent("chapter0.xhtml"))
        app.openBook(b,chapter:0); await app.waitForChapterLoad()
        XCTAssertEqual(errors.count,1)
        XCTAssertEqual(app.state.selectedBook,a.id)
        XCTAssertEqual(app.displayedBookID,a.id)
        XCTAssertEqual(app.currentChapter,9)
        XCTAssertEqual(app.currentText,text)
        XCTAssertEqual(app.titleLabel.stringValue,"A")
        app.updateProgress(); app.windowDidResignKey(Notification(name:NSWindow.didResignKeyNotification))
        try await app.persistence.flush(app.state).get()
        let saved = try LibraryState.load(from:app.stateURL)
        XCTAssertEqual(saved.selectedBook,a.id)
        XCTAssertEqual(saved.positions[a.id],position)
        XCTAssertNil(saved.positions[b.id])
        app.table.dataSource = app; app.search.stringValue = "章节 2"; app.filterChapters()
        XCTAssertEqual(app.filtered,[1]); XCTAssertEqual(app.table.selectedRow,0)
        app.search.stringValue = "#10"; app.filterChapters()
        XCTAssertEqual(app.filtered, [9]); XCTAssertEqual(app.table.selectedRow, 0)
        app.search.stringValue = "#11"; app.filterChapters()
        XCTAssertTrue(app.filtered.isEmpty); XCTAssertEqual(app.table.selectedRow, -1)
    }

    func testModifiedArrowKeysUseNativeTextSelection() {
        _ = NSApplication.shared
        let text = ReadingTextView(frame:NSRect(x:0,y:0,width:240,height:100))
        text.string = "Original synthetic text"; text.isEditable = false; text.isSelectable = true
        text.setSelectedRange(NSRange(location:3,length:0))
        var turns: [Int] = []; text.turnPage = { turns.append($0) }
        func key(_ code:UInt16,_ modifiers:NSEvent.ModifierFlags) -> NSEvent {
            NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:modifiers,timestamp:0,windowNumber:0,context:nil,characters:"",charactersIgnoringModifiers:"",isARepeat:false,keyCode:code)!
        }
        text.keyDown(with:key(124,.shift))
        XCTAssertTrue(turns.isEmpty)
        text.keyDown(with:key(124,[])); text.keyDown(with:key(49,.shift))
        XCTAssertEqual(turns,[1,-1])
    }

    @MainActor func testNavigationFocusPanelClosingAndHoverLifecycle() throws {
        _ = NSApplication.shared
        let app = ReaderApp(support:root)
        app.window = NSWindow(contentRect:NSRect(x:100,y:100,width:400,height:240),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        app.window.isReleasedWhenClosed = false; app.window.contentView = app.normalSurface
        app.mini = StealthWindow(contentRect:NSRect(x:100,y:100,width:240,height:130),styleMask:[.borderless],backing:.buffered,defer:false)
        app.mini.isReleasedWhenClosed = false; app.mini.contentView = app.miniSurface
        let settings = NSPanel(contentRect:NSRect(x:100,y:100,width:336,height:347),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        settings.isReleasedWhenClosed = false; app.settings = settings
        defer { app.window.close(); app.mini.close(); settings.close(); app.miniSurface.interaction.setHoverTracking(false) }
        app.window.orderFront(nil)
        app.window.makeFirstResponder(app.active.text)
        XCTAssertTrue(app.acceptsPageKeys(in:app.window))
        XCTAssertFalse(app.acceptsPageKeys(in:nil))
        let field = NSSearchField(frame:NSRect(x:0,y:0,width:160,height:24))
        app.normalSurface.addSubview(field); app.window.makeFirstResponder(field)
        XCTAssertFalse(app.acceptsPageKeys(in:app.window))
        let next = NSMenuItem(title:"Next",action:#selector(ReaderApp.nextPage),keyEquivalent:String(UnicodeScalar(NSRightArrowFunctionKey)!))
        XCTAssertFalse(app.validateMenuItem(next))
        settings.orderFront(nil)
        XCTAssertFalse(app.acceptsPageKeys(in:settings))
        app.closeReaderWindow(settings)
        XCTAssertFalse(settings.isVisible); XCTAssertTrue(app.window.isVisible)
        XCTAssertFalse(app.normalSurface.interaction.isHoverTracking)
        app.isStealth = true; app.mini.orderFront(nil); app.syncHoverToolbar()
        XCTAssertTrue(app.miniSurface.interaction.isHoverTracking)
        app.miniSurface.setVisualHidden(true); app.syncHoverToolbar()
        XCTAssertTrue(app.miniSurface.interaction.isHoverTracking,"Concealed transparent content must remain recoverable by double-click")
        app.hideReader()
        XCTAssertFalse(app.miniSurface.interaction.isHoverTracking)
    }

    @MainActor func testSettingsTargetAndControlsFitTheirPanel() throws {
        _ = NSApplication.shared
        let app = ReaderApp(support:root)
        let panel = NSPanel(contentRect:NSRect(x:100,y:100,width:SettingsPanelView.panelWidth,height:380),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        panel.isReleasedWhenClosed = false; app.settings = panel
        defer { panel.close() }
        var firstContentView: NSView?
        for tab in [0,1] {
            app.settingsTab = tab
            for section in 0...3 {
                app.settingsSection = section; app.rebuildSettings(); panel.orderFrontRegardless()
                panel.contentView!.layoutSubtreeIfNeeded(); panel.displayIfNeeded()
                let root = try XCTUnwrap(panel.contentView)
                if firstContentView == nil { firstContentView = root }
                XCTAssertTrue(root === firstContentView, "SwiftUI hosting view must be reused across section/tab switches")
                if section == 0 {
                    let title = tab == 0 ? "正常阅读排版" : "摸鱼小窗排版"
                    XCTAssertEqual(app.settingsModel.headerTitle, title)
                }
                let fitted = try XCTUnwrap(app.settingsHostController).sizeThatFits(in: NSSize(width: SettingsPanelView.panelWidth, height: 1200))
                XCTAssertEqual(root.bounds.width, SettingsPanelView.panelWidth, accuracy: 1.0)
                XCTAssertGreaterThanOrEqual(root.bounds.height + 1.0, fitted.height)
                if let output = ProcessInfo.processInfo.environment["MOREAD_VERIFY_UI_OUTPUT"] {
                    let directory = URL(fileURLWithPath:output)
                    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
                    let bitmap = root.bitmapImageRepForCachingDisplay(in:root.bounds)!
                    root.cacheDisplay(in:root.bounds,to:bitmap)
                    try bitmap.representation(using:.png,properties:[:])!.write(to:directory.appendingPathComponent("settings-\(tab)-\(section).png"))
                }
            }
        }
    }

    @MainActor func testCorruptLibraryQuarantinesAndRecoversCleanState() async throws {
        let support = root.appendingPathComponent("corrupt-support")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let app = ReaderApp(support: support)
        let corrupt = Data("{bad json".utf8)
        try corrupt.write(to: app.stateURL)
        var notices: [Error] = []
        app.errorHandler = { notices.append($0) }

        let quarantined = app.loadLibraryWithRecovery(now: Date(timeIntervalSince1970: 1_700_000_000))
        let backupURL = try XCTUnwrap(quarantined)
        XCTAssertTrue(backupURL.lastPathComponent.hasPrefix("library.json.corrupt."))
        XCTAssertEqual(try Data(contentsOf: backupURL), corrupt)
        XCTAssertFalse(FileManager.default.fileExists(atPath: app.stateURL.path))
        XCTAssertTrue(app.libraryLoaded)
        XCTAssertEqual(app.state, LibraryState())
        XCTAssertEqual(notices.count, 1)

        // Recovered app must cleanly persist new state without clobbering the quarantine backup.
        app.state.preferences.fontSize = 24
        try await app.persistence.flush(app.state).get()
        XCTAssertEqual(try LibraryState.load(from: app.stateURL).preferences.fontSize, 24)
        XCTAssertEqual(try Data(contentsOf: backupURL), corrupt)
    }

    @MainActor func testDynamicAboutVersionReadsBundleMetadata() {
        let info = ReaderApp.appVersionInfo()
        XCTAssertFalse(info.shortVersion.isEmpty)
        XCTAssertNotEqual(info.shortVersion, "1.3")
        XCTAssertNotEqual(info.shortVersion, "1.4.0")

        let custom = ReaderApp.appVersionInfo(infoDictionary: [
            "CFBundleShortVersionString": "2.3.4",
            "CFBundleVersion": "99",
        ])
        XCTAssertEqual(custom.shortVersion, "2.3.4")
        XCTAssertEqual(custom.buildVersion, "99")

        let fallback = ReaderApp.appVersionInfo(infoDictionary: [:])
        XCTAssertEqual(fallback.shortVersion, ReaderApp.fallbackShortVersion)
        XCTAssertEqual(fallback.shortVersion, "1.4.4")
        XCTAssertEqual(fallback.buildVersion, "")
    }

    @MainActor func testEmptyLibraryDisablesStealthLaunchAndHeaderControls() throws {
        _ = NSApplication.shared
        let suiteName = "mread-stealth-empty-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: "StealthMode")

        let app = ReaderApp(support: root.appendingPathComponent("empty-stealth"))
        try app.loadLibrary()
        app.buildWindow()
        app.buildMini()
        app.refreshLibrary()
        defer { app.window.close(); app.mini.close() }

        XCTAssertFalse(app.resolvedInitialStealthMode(defaults: defaults), "Empty library must open normal window even when StealthMode is true")
        XCTAssertTrue(app.topHairline?.isHidden == true)
        XCTAssertTrue(app.prevPageButton?.isHidden == true)
        XCTAssertTrue(app.nextPageButton?.isHidden == true)
        XCTAssertEqual(app.titleLabel.stringValue, "Mread")

        // Sidebar toggle clears .fullSizeContentView traffic lights when collapsed, and shifts back when expanded.
        if app.sidebarWidth?.constant == 0 { app.toggleSidebar() }
        XCTAssertEqual(app.sidebarToggleLeading?.constant, 78)
        app.toggleSidebar()
        XCTAssertEqual(app.sidebarToggleLeading?.constant, 20)

        let book = try makeBook(name: "Loaded", chapters: 2)
        app.state.books = [book]
        app.state.selectedBook = book.id
        XCTAssertTrue(app.resolvedInitialStealthMode(defaults: defaults))
    }

    @MainActor func testDynamicContextMenuAuxiliaryCloseAndEscRouting() throws {
        _ = NSApplication.shared
        let app = ReaderApp(support: root.appendingPathComponent("routing"))
        try app.loadLibrary()
        app.buildWindow()
        app.buildMini()
        defer { app.window.close(); app.mini.close(); app.settings?.close() }

        // Dynamic context menu reflects live stealth Quit inclusion and permission item.
        app.isStealth = false
        let normalMenu = try XCTUnwrap(app.normalSurface.text.contextMenuProvider?())
        XCTAssertFalse(normalMenu.items.contains { $0.title == "退出 Mread" })
        app.isStealth = true
        let stealthMenu = try XCTUnwrap(app.miniSurface.text.contextMenuProvider?())
        XCTAssertTrue(stealthMenu.items.contains { $0.title == "退出 Mread" })
        let statusMenu = app.contextMenu(includeQuit: true)
        XCTAssertTrue(statusMenu.items.contains { $0.title == "退出 Mread" })

        // Closing an auxiliary window (e.g. About panel) closes it without hiding the reader.
        app.isStealth = false
        app.window.orderFront(nil)
        let aux = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 260, height: 180), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        aux.isReleasedWhenClosed = false
        aux.orderFront(nil)
        app.closeReaderWindow(aux)
        XCTAssertFalse(aux.isVisible)
        XCTAssertTrue(app.window.isVisible)

        // focusSearch reveals hidden reader when a book is present.
        let book = try makeBook(name: "SearchBook", chapters: 2)
        app.state.books = [book]
        app.state.selectedBook = book.id
        app.window.orderOut(nil)
        app.focusSearch()
        XCTAssertTrue(app.window.isVisible)
        XCTAssertEqual(app.sidebarWidth?.constant, 0)

        // Esc in ChapterTable and DismissablePanel invokes cancel cleanly.
        var tableCancelled = false
        app.table.onCancel = { tableCancelled = true }
        let esc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53)!
        app.table.keyDown(with: esc)
        XCTAssertTrue(tableCancelled)

        var panelCancelled = false
        let dismissable = DismissablePanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 120), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        dismissable.onCancel = { panelCancelled = true }
        XCTAssertTrue(dismissable.performKeyEquivalent(with: esc))
        XCTAssertTrue(panelCancelled)
    }

    @MainActor func testChapterPickerPlacementEmptyStateAndSettingsPreviewAndAX() throws {
        _ = NSApplication.shared
        let screen = NSRect(x: 0, y: 0, width: 1200, height: 800)
        let panelSize = NSSize(width: 296, height: 360)
        let topAnchor = NSRect(x: 100, y: 600, width: 200, height: 80)
        let belowOrigin = ChapterPicker.frameOrigin(panelSize: panelSize, near: topAnchor, screen: screen)
        XCTAssertEqual(belowOrigin.y, topAnchor.minY - panelSize.height - 6, accuracy: 0.5)

        let bottomAnchor = NSRect(x: 100, y: 40, width: 200, height: 80)
        let flippedOrigin = ChapterPicker.frameOrigin(panelSize: panelSize, near: bottomAnchor, screen: screen)
        XCTAssertEqual(flippedOrigin.y, bottomAnchor.maxY + 6, accuracy: 0.5, "ChapterPicker must flip above anchor near screen bottom")

        let picker = ChapterPicker()
        let book = try makeBook(name: "PickerBook", chapters: 3)
        picker.present(book: book, chapter: 1, near: topAnchor, screen: screen)
        defer { picker.close() }
        XCTAssertTrue(picker.emptyLabel.isHidden)
        picker.search.stringValue = "NoMatchingChapterXYZ"
        picker.reload()
        XCTAssertTrue(picker.filtered.isEmpty)
        XCTAssertEqual(picker.table.selectedRow, -1)
        XCTAssertFalse(picker.emptyLabel.isHidden)

        // Settings preview & AX trust model checks + toggleStealth tab sync.
        let app = ReaderApp(support: root.appendingPathComponent("settings-model"))
        try app.loadLibrary()
        app.buildWindow()
        app.buildMini()
        defer { app.window.close(); app.mini.close(); app.settings?.close() }
        app.state.books = [book]
        app.state.selectedBook = book.id
        app.accessibilityTrustedProvider = { false }
        app.showSettings()
        XCTAssertFalse(app.settingsModel.accessibilityTrusted)
        XCTAssertEqual(app.settingsTab, 0)

        app.state.preferences.theme = "dark"
        app.state.preferences.stealthFontName = "mono"
        app.state.preferences.brightness = 0
        app.toggleStealth()
        XCTAssertEqual(app.settingsTab, 1, "toggleStealth must sync settingsTab while Settings is visible")
        XCTAssertEqual(app.settingsModel.previewFontName, "mono")
        XCTAssertTrue(app.settingsModel.previewIsDark(systemDark: false))
        XCTAssertEqual(app.settingsModel.previewTextAlpha, 0, accuracy: 0.0001)
    }

    private func makeBook(name:String,chapters:Int) throws -> Book {
        let directory = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at:directory.appendingPathComponent("META-INF"),withIntermediateDirectories:true)
        try "<container><rootfiles><rootfile full-path='book.opf'/></rootfiles></container>".write(to:directory.appendingPathComponent("META-INF/container.xml"),atomically:true,encoding:.utf8)
        let manifest = (0..<chapters).map { "<item id='c\($0)' href='chapter\($0).xhtml' media-type='application/xhtml+xml'/>" }.joined()
        let spine = (0..<chapters).map { "<itemref idref='c\($0)'/>" }.joined()
        try "<package><metadata><title>\(name)</title></metadata><manifest>\(manifest)</manifest><spine>\(spine)</spine></package>".write(to:directory.appendingPathComponent("book.opf"),atomically:true,encoding:.utf8)
        for index in 0..<chapters {
            try "<html><body><p>\(name) chapter \(index): original synthetic text.</p></body></html>".write(to:directory.appendingPathComponent("chapter\(index).xhtml"),atomically:true,encoding:.utf8)
        }
        return try EPUB.load(directory:directory)
    }
}
