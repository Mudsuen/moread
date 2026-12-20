import AppKit
import MudsUI
import ReaderCore

final class ChapterTable: NSTableView {
    var activateSelection: (() -> Void)?
    var onCancel: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            activateSelection?()
        } else if event.keyCode == 53 {
            onCancel?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

@MainActor final class ChapterPicker: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSWindowDelegate {
    let panel = DismissablePanel(contentRect: NSRect(x: 0, y: 0, width: 296, height: 360), styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
    let search = ReaderSearchField()
    let table = ChapterTable()
    let emptyLabel = NSTextField(labelWithString: "无匹配章节")
    private let rootView = ThemedLayerView()
    private var chapters: [Chapter] = []
    private(set) var filtered: [Int] = []
    private var current = 0
    var onSelect: ((Int) -> Void)?

    static func frameOrigin(panelSize: NSSize, near anchor: NSRect, screen: NSRect) -> NSPoint {
        let x = max(screen.minX, min(anchor.minX, screen.maxX - panelSize.width))
        let belowY = anchor.minY - panelSize.height - 6
        let aboveY = anchor.maxY + 6
        let y: CGFloat
        if belowY >= screen.minY {
            y = min(belowY, screen.maxY - panelSize.height)
        } else if aboveY + panelSize.height <= screen.maxY {
            y = aboveY
        } else {
            y = max(screen.minY, min(belowY, screen.maxY - panelSize.height))
        }
        return NSPoint(x: x, y: y)
    }

    override init() {
        super.init()
        panel.title = "目录"
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.titlebarAppearsTransparent = true
        panel.onCancel = { [weak self] in self?.close() }
        rootView.backgroundToken = ReaderPalette.panel
        panel.contentView = rootView

        search.placeholderString = "搜索章节或输入 #序号"
        search.delegate = self
        search.controlSize = .small
        search.setAccessibilityLabel("目录搜索")

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("chapter"))
        col.width = 264
        table.addTableColumn(col)
        table.headerView = nil
        table.rowHeight = 29
        table.backgroundColor = .clear
        table.style = .plain
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(choose)
        table.activateSelection = { [weak self] in self?.choose() }
        table.onCancel = { [weak self] in self?.close() }
        table.setAccessibilityLabel("章节目录")

        emptyLabel.font = .systemFont(ofSize: 12)
        emptyLabel.textColor = MUTokens.AppKit.ink3
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true

        for view in [search, scroll, emptyLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            rootView.addSubview(view)
        }
        NSLayoutConstraint.activate([
            search.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 12),
            search.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -12),
            search.topAnchor.constraint(equalTo: rootView.topAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 10),
            scroll.bottomAnchor.constraint(equalTo: rootView.bottomAnchor, constant: -8),
            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
    }

    func present(book: Book, chapter: Int, near anchor: NSRect, screen: NSRect) {
        chapters = book.chapters
        current = chapter
        search.stringValue = ""
        panel.title = "目录 · \(ReaderApp.displayTitle(for: book))"
        rootView.updateLayerAppearance()
        reload()
        let origin = Self.frameOrigin(panelSize: panel.frame.size, near: anchor, screen: screen)
        panel.setFrameOrigin(origin)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(search)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() { panel.orderOut(nil) }
    func windowDidResignKey(_ notification: Notification) { close() }
    func controlTextDidChange(_ obj: Notification) { reload() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.moveDown(_:)) {
            if table.selectedRow < 0, !filtered.isEmpty {
                table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            }
            panel.makeFirstResponder(table)
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) { choose(); return true }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) { close(); return true }
        return false
    }

    func reload() {
        filtered = chapters.matchingChapterIndices(search.stringValue)
        table.reloadData()
        if !filtered.isEmpty {
            let row = filtered.firstIndex(of: current) ?? 0
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        } else {
            table.deselectAll(nil)
        }
        emptyLabel.isHidden = !filtered.isEmpty
    }

    func numberOfRows(in tableView: NSTableView) -> Int { filtered.count }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { ReaderRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard filtered.indices.contains(row) else { return nil }
        let chapterIndex = filtered[row]
        let id = NSUserInterfaceItemIdentifier("chapter-cell")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? NSTableCellView()
        let indexTag = 9001
        let indexField: NSTextField
        if cell.textField == nil {
            cell.identifier = id
            let number = NSTextField(labelWithString: "")
            number.tag = indexTag
            number.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            number.textColor = MUTokens.AppKit.ink4
            number.setContentHuggingPriority(.required, for: .horizontal)
            number.setContentCompressionResistancePriority(.required, for: .horizontal)
            number.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(number)

            let field = NSTextField(labelWithString: "")
            field.font = .systemFont(ofSize: 12)
            field.lineBreakMode = .byTruncatingTail
            field.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(field)
            cell.textField = field

            NSLayoutConstraint.activate([
                number.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 7),
                number.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                field.leadingAnchor.constraint(equalTo: number.trailingAnchor, constant: 6),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -7),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            indexField = number
        } else {
            indexField = (cell.viewWithTag(indexTag) as? NSTextField) ?? NSTextField(labelWithString: "")
        }
        let chapterTitle = chapters[chapterIndex].title
        indexField.stringValue = "#\(chapterIndex + 1)"
        indexField.textColor = MUTokens.AppKit.ink4
        cell.textField?.stringValue = chapterTitle
        cell.textField?.textColor = MUTokens.AppKit.ink
        cell.toolTip = "#\(chapterIndex + 1) \(chapterTitle)"
        return cell
    }

    @objc private func choose() {
        guard filtered.indices.contains(table.selectedRow) else { return }
        let index = filtered[table.selectedRow]
        close()
        onSelect?(index)
    }
}
