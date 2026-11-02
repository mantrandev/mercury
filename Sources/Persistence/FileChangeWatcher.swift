import Darwin
import Dispatch
import Foundation

public final class FileChangeWatcher: @unchecked Sendable {
    public let url: URL
    private let debounce: DispatchTimeInterval
    private let handler: @Sendable () -> Void
    private let queue = DispatchQueue(label: "proxy_woman.file-watcher")
    private var directorySource: DispatchSourceFileSystemObject?
    private var fileSource: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?
    private var lastSignature: Signature?

    struct Signature: Equatable {
        var modified: Date?
        var size: Int?
        var inode: Int?
    }

    public init(url: URL, debounce: DispatchTimeInterval = .milliseconds(150), handler: @escaping @Sendable () -> Void) {
        self.url = url
        self.debounce = debounce
        self.handler = handler
    }

    deinit {
        directorySource?.cancel()
        fileSource?.cancel()
    }

    public func start() {
        queue.sync {
            let directory = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            lastSignature = signature()
            directorySource = makeSource(path: directory.path, events: [.write, .rename, .delete, .link])
            attachFileSource()
        }
    }

    public func stop() {
        queue.sync {
            pending?.cancel()
            directorySource?.cancel()
            fileSource?.cancel()
            directorySource = nil
            fileSource = nil
        }
    }

    private func makeSource(path: String, events: DispatchSource.FileSystemEvent) -> DispatchSourceFileSystemObject? {
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: events, queue: queue)
        source.setEventHandler { [weak self] in self?.changed() }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        return source
    }

    private func attachFileSource() {
        fileSource?.cancel()
        fileSource = makeSource(path: url.path, events: [.write, .extend, .delete, .rename, .attrib])
    }

    private func signature() -> Signature? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return Signature(
            modified: attributes[.modificationDate] as? Date,
            size: (attributes[.size] as? NSNumber)?.intValue,
            inode: (attributes[.systemFileNumber] as? NSNumber)?.intValue
        )
    }

    private func changed() {
        attachFileSource()
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let current = self.signature()
            guard current != self.lastSignature else { return }
            self.lastSignature = current
            guard current != nil else { return }
            self.handler()
        }
        pending = work
        queue.asyncAfter(deadline: .now() + debounce, execute: work)
    }
}
