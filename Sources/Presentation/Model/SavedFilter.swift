import Foundation
import SwiftUI

public struct SavedFilter: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var tokens: [FilterToken]
    public var searchText: String

    public init(id: UUID = UUID(), name: String, filter: FilterState) {
        self.id = id
        self.name = name
        tokens = filter.tokens
        searchText = filter.searchText
    }

    public var filter: FilterState { FilterState(tokens: tokens, searchText: searchText) }

    public static func defaultName(for filter: FilterState) -> String {
        let parts = filter.tokens.map(\.label) + [filter.searchText.trimmingCharacters(in: .whitespaces)].filter { !$0.isEmpty }
        return parts.isEmpty ? "Bộ lọc" : parts.joined(separator: " ")
    }

    public static func encode(_ filters: [SavedFilter]) -> Data {
        (try? JSONEncoder().encode(filters)) ?? Data()
    }

    public static func decode(_ data: Data) -> [SavedFilter] {
        (try? JSONDecoder().decode([SavedFilter].self, from: data)) ?? []
    }
}

extension WorkspaceModel {
    @discardableResult
    public func saveCurrentFilter(name: String) -> SavedFilter? {
        guard filter.isActive else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let saved = SavedFilter(name: trimmed.isEmpty ? SavedFilter.defaultName(for: filter) : trimmed, filter: filter)
        savedFilters.append(saved)
        onSavedFiltersChanged?(savedFilters)
        return saved
    }

    public func applySavedFilter(_ id: SavedFilter.ID) {
        guard let saved = savedFilters.first(where: { $0.id == id }) else { return }
        applyFilterNow(saved.filter)
    }

    public func renameSavedFilter(_ id: SavedFilter.ID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = savedFilters.firstIndex(where: { $0.id == id }) else { return }
        savedFilters[index].name = trimmed
        onSavedFiltersChanged?(savedFilters)
    }

    public func deleteSavedFilter(_ id: SavedFilter.ID) {
        savedFilters.removeAll { $0.id == id }
        onSavedFiltersChanged?(savedFilters)
    }

    public func isCurrentFilter(_ saved: SavedFilter) -> Bool {
        filter.tokens == saved.tokens && filter.searchText == saved.searchText
    }
}

extension WorkspaceModel {
    public var navigableScopes: [SidebarScope] {
        [.all, .pinned, .errors, .tunnels] + appGroups.map { .app($0.key) } + domainGroups.map { .domain($0.domain) }
    }

    public func moveScope(_ direction: MoveCommandDirection) {
        let scopes = navigableScopes
        let current = scopes.firstIndex(of: filter.scope) ?? 0
        let next: Int
        switch direction {
        case .up: next = max(0, current - 1)
        case .down: next = min(scopes.count - 1, current + 1)
        default: return
        }
        if next != current { filter.scope = scopes[next] }
    }
}
