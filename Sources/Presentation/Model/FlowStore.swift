import Domain
import Foundation

public struct FlowStore: Sendable {
    public static let defaultMaxFlows = 10_000
    public static let defaultMaxBodyBytes = 512 * 1024 * 1024

    public enum Change: Equatable, Sendable {
        case inserted(UUID)
        case updated(UUID)
        case ignored
    }

    public let maxFlows: Int
    public let maxBodyBytes: Int
    public private(set) var records: [FlowRecord] = []
    public private(set) var totalBodyBytes = 0
    public private(set) var evictedCount = 0
    private var numbers: [UUID: Int] = [:]
    private var nextNumber = 1

    public init(maxFlows: Int = defaultMaxFlows, maxBodyBytes: Int = defaultMaxBodyBytes) {
        self.maxFlows = maxFlows
        self.maxBodyBytes = maxBodyBytes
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
            totalBodyBytes -= records[index].storedBodyBytes
            records[index].update(flow: flow, completed: completed)
            totalBodyBytes += records[index].storedBodyBytes
            return .updated(flow.id)
        }
        guard allowInsert else { return .ignored }
        let record = FlowRecord(number: nextNumber, flow: flow, isCompleted: completed)
        nextNumber += 1
        records.append(record)
        numbers[flow.id] = record.number
        totalBodyBytes += record.storedBodyBytes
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
        totalBodyBytes = 0
        evictedCount = 0
    }

    private func index(of id: UUID) -> Int? {
        guard let number = numbers[id], let first = records.first else { return nil }
        let index = number - first.number
        return records.indices.contains(index) ? index : nil
    }

    private mutating func evictIfNeeded() {
        var dropCount = 0
        var bytes = totalBodyBytes
        while dropCount < records.count && (records.count - dropCount > maxFlows || bytes > maxBodyBytes) {
            bytes -= records[dropCount].storedBodyBytes
            dropCount += 1
        }
        guard dropCount > 0 else { return }
        for record in records.prefix(dropCount) {
            numbers[record.id] = nil
        }
        records.removeFirst(dropCount)
        totalBodyBytes = bytes
        evictedCount += dropCount
    }
}
