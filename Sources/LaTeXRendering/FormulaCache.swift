import Foundation

/// A small least-recently-used cache for typeset formulas.
///
/// A preview refresh re-typesets every formula in the document, but typing
/// changes at most one. The cache is bounded by entry count and by an
/// approximate byte budget so that a long session cannot grow it without
/// limit. Not thread-safe: the owner serializes access (`LaTeXMath.Engine`
/// holds its lock around it).
struct FormulaCache {
    struct Key: Hashable {
        let tex: String
        let display: Bool
    }

    private struct Entry {
        /// `nil` records a formula KaTeX rejected.
        var html: String?
        var tick: Int
        var cost: Int
    }

    private var entries: [Key: Entry] = [:]
    private var tick = 0
    private var bytes = 0
    private let capacity: Int
    private let byteBudget: Int

    init(capacity: Int, byteBudget: Int = 8 * 1_024 * 1_024) {
        precondition(capacity > 0 && byteBudget > 0)
        self.capacity = capacity
        self.byteBudget = byteBudget
    }

    var count: Int { entries.count }

    /// `nil` when the formula is not cached; `.some(nil)` when it is cached as
    /// a failure.
    mutating func value(for key: Key) -> String?? {
        guard var entry = entries[key] else { return nil }
        tick += 1
        entry.tick = tick
        entries[key] = entry
        return .some(entry.html)
    }

    mutating func insert(_ html: String?, for key: Key) {
        let cost = (key.tex.utf16.count + (html?.utf16.count ?? 0)) * 2
        guard cost <= byteBudget else { return }
        if let old = entries[key] { bytes -= old.cost }
        tick += 1
        entries[key] = Entry(html: html, tick: tick, cost: cost)
        bytes += cost
        while entries.count > capacity || bytes > byteBudget, let oldest = entries.min(by: { $0.value.tick < $1.value.tick }) {
            bytes -= oldest.value.cost
            entries[oldest.key] = nil
        }
    }
}
