import Foundation

/// Bounded LRU cache for extracted chapter plain text, capped by both entry count
/// and total UTF-16 code units so rapid chapter flipping avoids repeat disk/XML work
/// without unbounded memory growth.
public final class ChapterTextCache: @unchecked Sendable {
    public struct Key: Hashable, Sendable {
        public let bookID: String
        public let directory: String
        public let chapter: Int
        public let path: String

        public init(book: Book, chapter: Int) {
            self.bookID = book.id
            self.directory = book.directory
            self.chapter = chapter
            self.path = book.chapters.indices.contains(chapter) ? book.chapters[chapter].path : ""
        }
    }

    private struct Entry {
        let key: Key
        let text: String
        let cost: Int
    }

    public let maxEntries: Int
    public let maxUTF16Units: Int

    private let lock = NSLock()
    private var entries: [Entry] = [] // ordered oldest (0) -> most recently used (last)
    private var totalCost = 0

    public init(maxEntries: Int = 24, maxUTF16Units: Int = 2_000_000) {
        self.maxEntries = max(1, maxEntries)
        self.maxUTF16Units = max(1, maxUTF16Units)
    }

    public func text(for key: Key) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let index = entries.firstIndex(where: { $0.key == key }) else { return nil }
        let entry = entries.remove(at: index)
        entries.append(entry)
        return entry.text
    }

    public func insert(_ text: String, for key: Key) {
        let cost = text.utf16.count
        guard cost <= maxUTF16Units else { return }
        lock.lock()
        defer { lock.unlock() }
        if let existing = entries.firstIndex(where: { $0.key == key }) {
            totalCost -= entries[existing].cost
            entries.remove(at: existing)
        }
        entries.append(Entry(key: key, text: text, cost: cost))
        totalCost += cost
        while entries.count > maxEntries || totalCost > maxUTF16Units {
            let evicted = entries.removeFirst()
            totalCost -= evicted.cost
        }
    }

    public func removeAll(forBookID bookID: String) {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll { entry in
            if entry.key.bookID == bookID {
                totalCost -= entry.cost
                return true
            }
            return false
        }
    }

    public func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
        totalCost = 0
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    public var totalUTF16Units: Int {
        lock.lock()
        defer { lock.unlock() }
        return totalCost
    }
}
