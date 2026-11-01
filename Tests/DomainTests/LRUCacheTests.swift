import Domain
import Testing

struct LRUCacheTests {
    @Test func evictsLeastRecentlyUsedWhenFull() {
        var cache = LRUCache<String, Int>(capacity: 2)
        cache.insert(1, for: "a")
        cache.insert(2, for: "b")
        #expect(cache.value(for: "a") == 1)
        cache.insert(3, for: "c")
        #expect(cache.count == 2)
        #expect(cache.value(for: "b") == nil)
        #expect(cache.value(for: "a") == 1)
        #expect(cache.value(for: "c") == 3)
    }

    @Test func replacingKeyDoesNotEvict() {
        var cache = LRUCache<String, Int>(capacity: 2)
        cache.insert(1, for: "a")
        cache.insert(2, for: "b")
        cache.insert(9, for: "a")
        #expect(cache.count == 2)
        #expect(cache.value(for: "a") == 9)
        #expect(cache.value(for: "b") == 2)
    }
}
