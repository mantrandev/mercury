import Domain
import Foundation

public struct CommentDraft: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var text: String
}

extension WorkspaceModel {
    public var isReadOnly: Bool { documentName != nil }

    public func flash(_ text: String) {
        notice = text
    }

    public func targetIDs(clicked: UUID?) -> [UUID] {
        guard let clicked else { return orderedSelection() }
        return selectedIDs.contains(clicked) ? orderedSelection() : [clicked]
    }

    public func orderedSelection() -> [UUID] {
        let ids = selectedIDs.isEmpty ? Set(selection.map { [$0] } ?? []) : selectedIDs
        return store.records.filter { ids.contains($0.id) }.map(\.id)
    }

    public func togglePin(_ ids: [UUID]) {
        let pin = !ids.allSatisfy { store.record(id: $0)?.annotation.pinned == true }
        updateAnnotations(ids) { $0.pinned = pin }
    }

    public func setMark(_ ids: [UUID], _ mark: FlowMark?) {
        updateAnnotations(ids) { $0.mark = mark }
    }

    public func setComment(_ id: UUID, _ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        updateAnnotations([id]) { $0.comment = trimmed.isEmpty ? nil : trimmed }
    }

    public func beginComment(_ id: UUID) {
        commentDraft = CommentDraft(id: id, text: store.record(id: id)?.annotation.comment ?? "")
    }

    public func records(for scope: ExportScope) -> [FlowRecord] {
        switch scope {
        case .all: store.records
        case .filtered: visible
        case .selected: orderedSelection().compactMap { store.record(id: $0) }
        }
    }

    public func sessionItems(_ scope: ExportScope) -> [SessionItem] {
        records(for: scope).map { record in
            var flow = record.fullFlow
            if record.isWebSocket { flow.webSocketMessages = messages(for: record.id) }
            var decoded: Data?
            if let headers = flow.response?.headers, HeaderLookup.value("Content-Encoding", in: headers) != nil {
                decoded = try? BodyDecoder.decode(flow.responseBody, headers: headers)
            }
            return SessionItem(flow: flow, decodedResponse: decoded, annotation: record.annotation)
        }
    }

    public func exportData(_ scope: ExportScope) throws -> Data {
        guard let archiver else { throw CocoaError(.featureUnsupported) }
        return try archiver.encode(sessionItems(scope))
    }

    public func openSession(_ data: Data, name: String) throws {
        guard let archiver else { throw CocoaError(.featureUnsupported) }
        let items = try archiver.decode(data)
        loadSession(items, name: name)
    }

    public func loadSession(_ items: [SessionItem], name: String) {
        documentName = name
        ingest(items.map { .completed($0.flow) })
        if isRecording { toggleRecording() }
        acknowledgeNewFlows()
        for item in items where !item.annotation.isEmpty {
            store.annotate(item.flow.id) { $0 = item.annotation }
        }
        recomputeVisible()
        refreshSidebar()
    }
}
