import Domain
import Foundation

public struct FlowStore: Sendable {
    public static let defaultMaxFlows = 10_000
    public static let defaultMaxBytes = 512 * 1024 * 1024

    public enum Change: Equatable, Sendable {
        case inserted(UUID)
        case updated(UUID)
        case ignored
    }

    public let maxFlows: Int
    public let maxBytes: Int
    public private(set) var records: [FlowRecord] = []
    public private(set) var totalBytes = 0
    public private(set) var evictedCount = 0
    public private(set) var lastEvictedBytes = 0
    public private(set) var lastEvictedCount = 0
    public let maxSpoolBytes: Int
    public private(set) var spoolBytes = 0
    private var releasedSpools: [UUID] = []
    private var numbers: [UUID: Int] = [:]
    private var nextNumber = 1

    public init(maxFlows: Int = defaultMaxFlows, maxBytes: Int = defaultMaxBytes, maxSpoolBytes: Int = BodySpool.defaultMaxDiskBytes) {
        self.maxFlows = maxFlows
        self.maxBytes = maxBytes
        self.maxSpoolBytes = maxSpoolBytes
    }

    public var count: Int { records.count }

    public func contains(_ id: UUID) -> Bool { numbers[id] != nil }

    public func record(id: UUID) -> FlowRecord? {
        guard let index = index(of: id) else { return nil }
        return records[index]
    }

    @discardableResult
    public mutating func apply(_ event: FlowEvent, allowInsert: Bool = true) -> Change {
        apply(batch: [event], allowInsert: allowInsert)[0]
    }

    @discardableResult
    public mutating func apply(batch events: [FlowEvent], allowInsert: Bool = true) -> [Change] {
        let changes = events.map { applyWithoutEviction($0, allowInsert: allowInsert) }
        evictIfNeeded()
        return changes.map { change in
            switch change {
            case .inserted(let id), .updated(let id): contains(id) ? change : .ignored
            case .ignored: .ignored
            }
        }
    }

    private mutating func applyWithoutEviction(_ event: FlowEvent, allowInsert: Bool) -> Change {
        let (flow, completed): (Flow, Bool) = switch event {
        case .started(let flow): (flow, false)
        case .completed(let flow): (flow, true)
        }
        if let index = index(of: flow.id) {
            if records[index].isCompleted && !completed { return .ignored }
            totalBytes -= records[index].estimatedBytes
            if records[index].isSpooled {
                spoolBytes -= records[index].spooledBytes
                releasedSpools.append(flow.id)
            }
            records[index].update(flow: flow, completed: completed)
            totalBytes += records[index].estimatedBytes
            return .updated(flow.id)
        }
        guard allowInsert else { return .ignored }
        let record = FlowRecord(number: nextNumber, flow: flow, isCompleted: completed)
        nextNumber += 1
        records.append(record)
        numbers[flow.id] = record.number
        totalBytes += record.estimatedBytes
        return .inserted(flow.id)
    }

    public mutating func setPaused(_ id: UUID, _ paused: Bool) {
        guard let index = index(of: id) else { return }
        records[index].setPaused(paused)
    }

    public mutating func annotate(_ id: UUID, _ change: (inout FlowAnnotation) -> Void) {
        guard let index = index(of: id) else { return }
        var annotation = records[index].annotation
        change(&annotation)
        records[index].annotate(annotation)
    }

    public mutating func removeAll() {
        records.removeAll()
        numbers.removeAll()
        totalBytes = 0
        spoolBytes = 0
        releasedSpools.removeAll()
        evictedCount = 0
    }

    private func index(of id: UUID) -> Int? {
        guard let number = numbers[id], let first = records.first else { return nil }
        let index = number - first.number
        return records.indices.contains(index) ? index : nil
    }

    @discardableResult
    public mutating func attachSpool(_ result: SpoolResult) -> Bool {
        guard let index = index(of: result.id), records[index].revision == result.revision, !records[index].isSpooled else { return false }
        totalBytes -= records[index].estimatedBytes
        records[index].attachSpool(result)
        totalBytes += records[index].estimatedBytes
        spoolBytes += result.bytes
        evictIfNeeded()
        return contains(result.id)
    }

    @discardableResult
    mutating func attachBodyText(_ result: BodyTextResult) -> Bool {
        guard let index = index(of: result.id), records[index].revision == result.revision, records[index].bodyTextPending else { return false }
        totalBytes -= records[index].estimatedBytes
        records[index].attachBodyText(result.text)
        totalBytes += records[index].estimatedBytes
        return true
    }

    public mutating func takeReleasedSpools() -> [UUID] {
        defer { releasedSpools.removeAll() }
        return releasedSpools
    }

    private mutating func evictIfNeeded() {
        var dropCount = 0
        var bytes = totalBytes
        var spool = spoolBytes
        while dropCount < records.count && (records.count - dropCount > maxFlows || bytes > maxBytes || spool > maxSpoolBytes) {
            bytes -= records[dropCount].estimatedBytes
            spool -= records[dropCount].spooledBytes
            if records[dropCount].isSpooled { releasedSpools.append(records[dropCount].id) }
            dropCount += 1
        }
        lastEvictedCount = dropCount
        lastEvictedBytes = totalBytes - bytes
        guard dropCount > 0 else { return }
        for record in records.prefix(dropCount) {
            numbers[record.id] = nil
        }
        records.removeFirst(dropCount)
        totalBytes = bytes
        spoolBytes = spool
        evictedCount += dropCount
    }
}
