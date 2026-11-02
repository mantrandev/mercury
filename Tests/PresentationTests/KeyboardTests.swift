import AppKit
import Domain
import Foundation
import SwiftUI
import Testing
@testable import Presentation

@MainActor
struct KeyboardTests {
    private func window(_ model: WorkspaceModel) -> (NSWindow, NSHostingView<MainWindow>) {
        _ = NSApplication.shared
        let hosting = NSHostingView(rootView: MainWindow(model: model, inspectorPresented: true))
        hosting.sceneBridgingOptions = [.toolbars, .title]
        let window = FocusedWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 1440, height: 900), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFrontRegardless()
        AccessibilityAudit.spin(1.0)
        return (window, hosting)
    }

    private func populated() -> WorkspaceModel {
        let model = WorkspaceModel(batchInterval: .milliseconds(10))
        model.proxyState = .running(host: "127.0.0.1", port: 9091)
        model.ingest(SampleFlows.events())
        model.selection = SampleFlows.selectedDecryptedID
        return model
    }

    private func table(in view: NSView) -> FlowNSTableView? {
        if let table = view as? FlowNSTableView { return table }
        for subview in view.subviews {
            if let found = table(in: subview) { return found }
        }
        return nil
    }

    @Test func tabCyclesSidebarTableDetailInspector() throws {
        #expect(FocusRegion.sidebar.next(forward: true, inspectorShown: true) == .table)
        #expect(FocusRegion.table.next(forward: true, inspectorShown: true) == .detail)
        #expect(FocusRegion.detail.next(forward: true, inspectorShown: true) == .inspector)
        #expect(FocusRegion.inspector.next(forward: true, inspectorShown: true) == .sidebar)
        #expect(FocusRegion.detail.next(forward: true, inspectorShown: false) == .sidebar)
        #expect(FocusRegion.sidebar.next(forward: false, inspectorShown: true) == .inspector)

        let model = populated()
        let (window, hosting) = window(model)
        let table = try #require(table(in: hosting))
        window.makeFirstResponder(table)
        table.insertTab(nil)
        #expect(model.focusRequest?.region == .detail)
        table.insertBacktab(nil)
        #expect(model.focusRequest?.region == .sidebar)
        AccessibilityAudit.spin(0.1)
        window.makeFirstResponder(nil)
        model.requestFocus(.table)
        AccessibilityAudit.spin(0.2)
        #expect(window.firstResponder === table)
        #expect(model.focusedRegion == .table)
        window.close()
    }

    @Test func escapeDeselectsRowsAndCommandFFocusesSearch() throws {
        let model = populated()
        let (window, hosting) = window(model)
        let table = try #require(table(in: hosting))
        #expect(table.selectedRow >= 0)
        window.makeFirstResponder(table)
        table.cancelOperation(nil)
        AccessibilityAudit.spin(0.1)
        #expect(table.selectedRow == -1)
        #expect(model.selection == nil)
        #expect(SearchFocus.focus(in: window))
        window.close()
    }

    @Test func rowAccessibilityLabelIsCombined() throws {
        let model = populated()
        let (window, hosting) = window(model)
        let table = try #require(table(in: hosting))
        #expect(table.accessibilityLabel() == "Danh sách flow")
        let row = try #require(table.rowView(atRow: table.selectedRow, makeIfNecessary: true) as? FlowRowView)
        let label = try #require(row.accessibilityLabel())
        #expect(label.contains("POST"))
        #expect(label.contains("api.acme.dev"))
        #expect(label.contains("trạng thái 201"))
        let tunnel = try #require(model.store.record(id: SampleFlows.selectedTunnelID))
        let tunnelLabel = FlowCellRenderer.rowAccessibilityLabel(tunnel)
        #expect(tunnelLabel.contains("tunnel tới maps.apple.com:443"))
        window.close()
    }

    @Test func arrowKeysMoveSidebarScope() {
        let model = populated()
        model.refreshSidebar()
        #expect(model.filter.scope == .all)
        model.moveScope(.down)
        #expect(model.filter.scope == .pinned)
        model.moveScope(.down)
        model.moveScope(.up)
        #expect(model.filter.scope == .pinned)
        model.moveScope(.up)
        model.moveScope(.up)
        #expect(model.filter.scope == .all)
    }
}
