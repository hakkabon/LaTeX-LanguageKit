import Testing
@testable import LaTeXRendering

struct FormulaCacheTests {
    @Test func formulaCacheRemembersHitsAndFailures() {
        var cache = FormulaCache(capacity: 4)
        let key = FormulaCache.Key(tex: "x^2", display: false)
        #expect(cache.value(for: key) == nil)
        cache.insert("<math/>", for: key)
        #expect(cache.value(for: key) == .some("<math/>"))
        let bad = FormulaCache.Key(tex: "\\bad", display: true)
        cache.insert(nil, for: bad)
        // Cached as a failure: present, with no result.
        let hit = cache.value(for: bad)
        #expect(hit != nil)
        #expect(hit! == nil)
        // Display mode is part of the key.
        #expect(cache.value(for: .init(tex: "x^2", display: true)) == nil)
    }

    @Test func formulaCacheEvictsTheLeastRecentlyUsed() {
        var cache = FormulaCache(capacity: 3)
        func key(_ i: Int) -> FormulaCache.Key { .init(tex: "f\(i)", display: false) }
        for i in 0..<3 { cache.insert("h\(i)", for: key(i)) }
        _ = cache.value(for: key(0))          // 0 is now the most recent
        cache.insert("h3", for: key(3))       // evicts 1
        #expect(cache.count == 3)
        #expect(cache.value(for: key(1)) == nil)
        #expect(cache.value(for: key(0)) != nil)
        #expect(cache.value(for: key(2)) != nil)
        #expect(cache.value(for: key(3)) != nil)
    }

    @Test func formulaCacheRespectsTheByteBudget() {
        var cache = FormulaCache(capacity: 100, byteBudget: 1_000)
        for i in 0..<20 { cache.insert(String(repeating: "x", count: 100), for: .init(tex: "f\(i)", display: false)) }
        #expect(cache.count < 20)
        // An entry larger than the whole budget is not stored.
        cache.insert(String(repeating: "x", count: 5_000), for: .init(tex: "huge", display: false))
        #expect(cache.value(for: .init(tex: "huge", display: false)) == nil)
    }
}
