import AppKit
import SwiftUI

enum FlowColumn: String, CaseIterable {
    case number, glyph, method, status, url, client, time, size

    var title: String {
        switch self {
        case .number: "#"
        case .glyph: ""
        case .method: "Method"
        case .status: "Status"
        case .url: "URL"
        case .client: "Client"
        case .time: "Time"
        case .size: "Size"
        }
    }

    var widths: (min: CGFloat, ideal: CGFloat, max: CGFloat) {
        switch self {
        case .number: (36, 44, 64)
        case .glyph: (28, 28, 28)
        case .method: (56, 64, 72)
        case .status: (56, 72, 80)
        case .url: (200, 320, 10_000)
        case .client: (88, 128, 200)
        case .time: (56, 64, 96)
        case .size: (56, 64, 96)
        }
    }

    var headerAlignment: NSTextAlignment {
        switch self {
        case .number, .time, .size: .right
        case .glyph: .center
        default: .left
        }
    }

    @MainActor
    var headerTitle: NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = headerAlignment
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: PWNSColor.textTertiary, .paragraphStyle: paragraph]
        guard self == .glyph else { return NSAttributedString(string: title, attributes: attributes) }
        let text = NSMutableAttributedString(attributedString: FlowCellRenderer.symbolString("point.3.connected.trianglepath.dotted", size: 10, color: PWNSColor.textTertiary))
        text.addAttributes(attributes, range: NSRange(location: 0, length: text.length))
        return text
    }
}

final class FlowRowView: NSTableRowView {
    var isAlternate = false {
        didSet { if oldValue != isAlternate { needsDisplay = true } }
    }

    private var windowFocused: Bool { window?.isKeyWindow ?? false }

    override func drawBackground(in dirtyRect: NSRect) {
        (isAlternate ? PWNSColor.surfaceAlt : PWNSColor.surface).setFill()
        dirtyRect.fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        (windowFocused ? PWNSColor.selection : PWNSColor.selectionInactive).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 1), xRadius: 6, yRadius: 6).fill()
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        isSelected && windowFocused ? .emphasized : .normal
    }

    override var isSelected: Bool {
        didSet { if oldValue != isSelected { refreshFocus() } }
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        (subview as? FlowCellView)?.backgroundStyle = interiorBackgroundStyle
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshFocus()
    }

    func refreshFocus() {
        needsDisplay = true
        let style = interiorBackgroundStyle
        for case let cell as FlowCellView in subviews {
            cell.backgroundStyle = style
        }
    }
}

struct FlowTableView: NSViewRepresentable {
    let rows: [FlowRecord]
    @Binding var selection: UUID?
    let scrollRequest: Int
    let onAtBottomChange: (Bool) -> Void
    var onEnableDecryption: (String) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        table.style = .plain
        table.rowHeight = PWMetrics.rowHeight
        table.intercellSpacing = NSSize(width: 8, height: 0)
        table.usesAlternatingRowBackgroundColors = false
        table.gridStyleMask = []
        table.backgroundColor = PWNSColor.surface
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.selectionHighlightStyle = .regular
        for column in FlowColumn.allCases {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            let widths = column.widths
            tableColumn.minWidth = widths.min
            tableColumn.maxWidth = widths.max
            tableColumn.width = widths.ideal
            tableColumn.resizingMask = column == .url ? [.autoresizingMask, .userResizingMask] : (column == .glyph ? [] : .userResizingMask)
            tableColumn.headerCell.attributedStringValue = column.headerTitle
            tableColumn.headerCell.alignment = column.headerAlignment
            tableColumn.headerToolTip = column == .glyph ? "Đường đi" : nil
            table.addTableColumn(tableColumn)
        }
        if let header = table.headerView {
            header.frame = NSRect(x: 0, y: 0, width: header.frame.width, height: 24)
        }
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = PWNSColor.surface
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.attach(table: table, scroll: scroll)
        coordinator.apply(rows: rows, selection: selection)
        DispatchQueue.main.async { coordinator.fitColumns() }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.apply(rows: rows, selection: selection)
        if coordinator.lastScrollRequest != scrollRequest {
            coordinator.lastScrollRequest = scrollRequest
            coordinator.scrollToBottom()
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        var parent: FlowTableView?
        var lastScrollRequest = 0
        private(set) var rows: [FlowRecord] = []
        private weak var table: NSTableView?
        private weak var scroll: NSScrollView?
        private var syncing = false
        private var selectedCache: (id: UUID, number: Int)?
        private var lastAtBottom: Bool?

        func attach(table: NSTableView, scroll: NSScrollView) {
            self.table = table
            self.scroll = scroll
            table.dataSource = self
            table.delegate = self
            let menu = NSMenu()
            menu.delegate = self
            table.menu = menu
            scroll.contentView.postsBoundsChangedNotifications = true
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
            table.postsFrameChangedNotifications = true
            center.addObserver(self, selector: #selector(scrolled), name: NSView.frameDidChangeNotification, object: table)
            scroll.contentView.postsFrameChangedNotifications = true
            center.addObserver(self, selector: #selector(fitColumns), name: NSView.frameDidChangeNotification, object: scroll.contentView)
            center.addObserver(self, selector: #selector(focusChanged), name: NSWindow.didBecomeKeyNotification, object: nil)
            center.addObserver(self, selector: #selector(focusChanged), name: NSWindow.didResignKeyNotification, object: nil)
        }

        func apply(rows newRows: [FlowRecord], selection: UUID?) {
            guard let table else { return }
            let old = rows
            rows = newRows
            if old.isEmpty || newRows.isEmpty {
                table.reloadData()
            } else if newRows.count >= old.count && newRows[0].id == old[0].id && newRows[old.count - 1].id == old[old.count - 1].id {
                if newRows.count > old.count { table.noteNumberOfRowsChanged() }
                let visible = table.rows(in: table.visibleRect)
                var changed = IndexSet()
                for index in visible.location..<min(visible.location + visible.length, old.count) where old[index] != newRows[index] {
                    changed.insert(index)
                }
                if !changed.isEmpty {
                    table.reloadData(forRowIndexes: changed, columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
                }
            } else if let dropped = trimmedPrefix(old: old, new: newRows) {
                applyTrim(dropped: dropped, old: old, new: newRows)
            } else {
                reloadKeepingPosition(old: old)
            }
            syncSelection(selection)
            scrolled()
        }

        private func trimmedPrefix(old: [FlowRecord], new: [FlowRecord]) -> Int? {
            guard let first = new.first, first.number > old[0].number else { return nil }
            var low = 0
            var high = old.count
            while low < high {
                let mid = (low + high) / 2
                if old[mid].number < first.number { low = mid + 1 } else { high = mid }
            }
            let dropped = low
            let kept = old.count - dropped
            guard dropped < old.count, kept <= new.count, old[dropped].id == first.id, new[kept - 1].id == old[old.count - 1].id else { return nil }
            return dropped
        }

        private func applyTrim(dropped: Int, old: [FlowRecord], new: [FlowRecord]) {
            guard let table, let scroll else { return }
            let kept = old.count - dropped
            let originY = scroll.contentView.bounds.minY
            let shifted = max(0, originY - CGFloat(dropped) * table.rowHeight)
            if originY < CGFloat(dropped) * table.rowHeight {
                table.noteNumberOfRowsChanged()
                let visible = table.rows(in: table.visibleRect)
                if visible.length > 0 {
                    table.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<min(visible.location + visible.length, new.count)), columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
                }
                return
            }
            table.beginUpdates()
            table.removeRows(at: IndexSet(integersIn: 0..<dropped), withAnimation: [])
            if new.count > kept {
                table.insertRows(at: IndexSet(integersIn: kept..<new.count), withAnimation: [])
            }
            if shifted != originY {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: shifted))
            }
            table.endUpdates()
            scroll.reflectScrolledClipView(scroll.contentView)
            let visible = table.rows(in: table.visibleRect)
            var changed = IndexSet()
            for index in visible.location..<min(visible.location + visible.length, kept) where old[index + dropped] != new[index] {
                changed.insert(index)
            }
            if !changed.isEmpty {
                table.reloadData(forRowIndexes: changed, columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
            }
            table.enumerateAvailableRowViews { rowView, row in
                (rowView as? FlowRowView)?.isAlternate = row % 2 == 1
                rowView.needsDisplay = true
            }
        }

        private func reloadKeepingPosition(old: [FlowRecord]) {
            guard let table, let scroll else { return }
            let visible = table.rows(in: table.visibleRect)
            let anchor: (number: Int, offset: CGFloat)? = old.indices.contains(visible.location)
                ? (old[visible.location].number, table.rect(ofRow: visible.location).minY - scroll.contentView.bounds.minY)
                : nil
            table.noteNumberOfRowsChanged()
            if let anchor, let index = index(ofNumber: anchor.number) ?? nearestIndex(atLeast: anchor.number) {
                let y = max(0, table.rect(ofRow: index).minY - anchor.offset)
                scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            let shown = table.rows(in: table.visibleRect)
            if shown.length > 0, shown.location < rows.count {
                table.reloadData(forRowIndexes: IndexSet(integersIn: shown.location..<min(shown.location + shown.length, rows.count)), columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
            }
        }

        private func index(ofNumber number: Int) -> Int? {
            guard let index = nearestIndex(atLeast: number), rows[index].number == number else { return nil }
            return index
        }

        private func nearestIndex(atLeast number: Int) -> Int? {
            var low = 0
            var high = rows.count
            while low < high {
                let mid = (low + high) / 2
                if rows[mid].number < number { low = mid + 1 } else { high = mid }
            }
            return low < rows.count ? low : nil
        }

        private func syncSelection(_ selection: UUID?) {
            guard let table else { return }
            var target: Int?
            if let selection {
                if let cache = selectedCache, cache.id == selection {
                    target = index(ofNumber: cache.number)
                } else if let found = rows.firstIndex(where: { $0.id == selection }) {
                    selectedCache = (selection, rows[found].number)
                    target = found
                }
            }
            syncing = true
            if let target {
                if table.selectedRow != target {
                    table.selectRowIndexes(IndexSet(integer: target), byExtendingSelection: false)
                }
            } else if table.selectedRow != -1 {
                table.deselectAll(nil)
            }
            syncing = false
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let identifier = NSUserInterfaceItemIdentifier("flowRow")
            let view = tableView.makeView(withIdentifier: identifier, owner: nil) as? FlowRowView ?? {
                let created = FlowRowView()
                created.identifier = identifier
                return created
            }()
            view.isAlternate = row % 2 == 1
            return view
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn, let column = FlowColumn(rawValue: tableColumn.identifier.rawValue), rows.indices.contains(row) else { return nil }
            let cell = tableView.makeView(withIdentifier: tableColumn.identifier, owner: nil) as? FlowCellView ?? {
                let created = FlowCellView()
                created.identifier = tableColumn.identifier
                return created
            }()
            cell.configure(column: column, record: rows[row])
            return cell
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !syncing, let table else { return }
            let row = table.selectedRow
            let id = rows.indices.contains(row) ? rows[row].id : nil
            if let id { selectedCache = (id, rows[row].number) }
            if parent?.selection != id { parent?.selection = id }
        }

        func tableViewColumnDidResize(_ notification: Notification) {
            guard let column = notification.userInfo?["NSTableColumn"] as? NSTableColumn, column.identifier.rawValue != FlowColumn.url.rawValue else { return }
            fitColumns()
        }

        @objc func fitColumns() {
            guard let table, let scroll, let url = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(FlowColumn.url.rawValue)) else { return }
            let others = table.tableColumns.filter { $0 !== url }.reduce(CGFloat(0)) { $0 + $1.width }
            let spacing = table.intercellSpacing.width * CGFloat(table.numberOfColumns)
            let target = max(url.minWidth, floor(scroll.contentView.bounds.width - others - spacing))
            if abs(url.width - target) > 0.5 { url.width = target }
        }

        @objc func scrolled() {
            guard let table, table.numberOfRows > 0 else { return }
            let shown = table.rows(in: table.visibleRect)
            let atBottom = shown.length > 0 && shown.location + shown.length >= table.numberOfRows
            guard atBottom || atBottom != lastAtBottom else { return }
            lastAtBottom = atBottom
            let callback = parent?.onAtBottomChange
            DispatchQueue.main.async { callback?(atBottom) }
        }

        @objc func focusChanged(_ notification: Notification) {
            guard let table, (notification.object as? NSWindow) === table.window else { return }
            table.enumerateAvailableRowViews { rowView, _ in
                (rowView as? FlowRowView)?.refreshFocus()
            }
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let table, rows.indices.contains(table.clickedRow) else { return }
            let record = rows[table.clickedRow]
            let copy = NSMenuItem(title: "Copy URL", action: #selector(copyURL(_:)), keyEquivalent: "")
            copy.target = self
            copy.representedObject = record.displayURL
            menu.addItem(copy)
            if record.isTunnel {
                menu.addItem(.separator())
                let enable = NSMenuItem(title: "Bật giải mã cho " + record.host, action: #selector(enableDecryption(_:)), keyEquivalent: "")
                enable.target = self
                enable.representedObject = record.host
                menu.addItem(enable)
            }
        }

        @objc func copyURL(_ sender: NSMenuItem) {
            guard let url = sender.representedObject as? String else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url, forType: .string)
        }

        @objc func enableDecryption(_ sender: NSMenuItem) {
            guard let host = sender.representedObject as? String else { return }
            parent?.onEnableDecryption(host)
        }

        func scrollToBottom() {
            guard let table, table.numberOfRows > 0 else { return }
            table.scrollRowToVisible(table.numberOfRows - 1)
        }
    }
}

struct FlowTable: View {
    @Bindable var model: WorkspaceModel
    @State private var scrollRequest = 0

    var body: some View {
        VStack(spacing: 0) {
            FlowTableView(
                rows: model.visible,
                selection: $model.selection,
                scrollRequest: scrollRequest,
                onAtBottomChange: { atBottom in
                    if atBottom { model.acknowledgeNewFlows() }
                },
                onEnableDecryption: { host in
                    Task { await model.enableDecryption(for: host) }
                }
            )
            if model.newFlowCount > 0 {
                HStack {
                    Spacer()
                    NewFlowsPill(count: model.newFlowCount) {
                        scrollRequest += 1
                        model.acknowledgeNewFlows()
                    }
                }
                .padding(.horizontal, PWSpace.s3)
                .frame(height: 32)
                .background(PWColor.bgWindow)
                .overlay(alignment: .top) { Rectangle().fill(PWColor.borderSubtle).frame(height: 1) }
            }
        }
    }
}

struct NewFlowsPill: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: PWSpace.s1) {
                Image(systemName: "arrow.down").font(.system(size: 10, weight: .bold))
                Text(verbatim: "\(CountFormat.string(count)) flow mới").font(.system(size: 12, weight: .medium)).monospacedDigit()
            }
            .foregroundStyle(PWColor.textOnAccent)
            .padding(.horizontal, PWSpace.s3)
            .frame(height: 24)
            .background(Capsule().fill(PWColor.accentFill))
        }
        .buttonStyle(.plain)
        .keyboardShortcut("j", modifiers: .command)
        .help("Tới flow mới nhất (⌘J)")
    }
}
