import Foundation
import Persistence
import Testing

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.withLock { value += 1 } }
    var count: Int { lock.withLock { value } }
}

struct FileChangeWatcherTests {
    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func firesOnAtomicAndInPlaceWritesOnly() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "pw-watch-\(UUID().uuidString)")
        let url = directory.appending(path: "rules.json")
        let counter = Counter()
        let watcher = FileChangeWatcher(url: url, debounce: .milliseconds(30)) { counter.increment() }
        watcher.start()
        try await Task.sleep(for: .milliseconds(50))
        #expect(counter.count == 0)

        try Data("{\"rules\":[]}".utf8).write(to: url, options: .atomic)
        try await waitFor { counter.count == 1 }
        #expect(counter.count == 1)

        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(" ".utf8))
        try handle.close()
        try await waitFor { counter.count == 2 }
        #expect(counter.count == 2)

        try Data("other".utf8).write(to: directory.appending(path: "unrelated.json"), options: .atomic)
        try await Task.sleep(for: .milliseconds(150))
        #expect(counter.count == 2)

        watcher.stop()
        try Data("{}".utf8).write(to: url, options: .atomic)
        try await Task.sleep(for: .milliseconds(150))
        #expect(counter.count == 2)
        try? FileManager.default.removeItem(at: directory)
    }
}
