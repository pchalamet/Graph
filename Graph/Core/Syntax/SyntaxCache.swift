import Foundation

/// Highlight results keyed by file content. Highlighting dominates the cost of loading a diff, and most reloads
/// (staging a hunk, flipping between two files) leave one side's text unchanged, so only the side that changed
/// is parsed again.
final class SyntaxCache: @unchecked Sendable {
    static let shared = SyntaxCache()

    struct Key: Hashable {
        let language: SyntaxLanguage
        let lineCount: Int
        let hash: Int
    }

    /// `spans == nil` records "this text can't be highlighted" (too large, parse failure) so it isn't retried.
    struct Entry { let spans: [[SyntaxSpan]]? }

    private let lock = NSLock()
    private var entries: [Key: Entry] = [:]
    private var order: [Key] = []
    private let capacity: Int

    init(capacity: Int = 32) {
        self.capacity = max(1, capacity)
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return entries.count
    }

    static func key(lines: [String], language: SyntaxLanguage) -> Key {
        var hasher = Hasher()
        for line in lines { hasher.combine(line) }
        return Key(language: language, lineCount: lines.count, hash: hasher.finalize())
    }

    func entry(for key: Key) -> Entry? {
        lock.lock(); defer { lock.unlock() }
        guard let hit = entries[key] else { return nil }
        if order.last != key, let idx = order.firstIndex(of: key) {
            order.remove(at: idx)
            order.append(key)
        }
        return hit
    }

    func store(_ spans: [[SyntaxSpan]]?, for key: Key) {
        lock.lock(); defer { lock.unlock() }
        if let idx = order.firstIndex(of: key) {
            order.remove(at: idx)
        }
        order.append(key)
        entries[key] = Entry(spans: spans)
        while order.count > capacity { entries[order.removeFirst()] = nil }
    }
}
