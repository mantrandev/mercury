import AppKit
import SwiftUI

enum FlowColumn: String, CaseIterable {
    case number, glyph, method, httpProtocol, status, url, client, comment, time, size

    static let toggleable: [FlowColumn] = [.httpProtocol, .client, .comment, .time, .size]

    var title: String {
        switch self {
        case .number: "#"
        case .glyph: ""
        case .method: "Method"
        case .httpProtocol: "Giao thức"
        case .status: "Status"
        case .url: "URL"
        case .client: "Client"
        case .comment: "Ghi chú"
        case .time: "Time"
        case .size: "Size"
        }
    }

    var widths: (min: CGFloat, ideal: CGFloat, max: CGFloat) {
        switch self {
        case .number: (36, 44, 64)
        case .glyph: (40, 40, 40)
        case .method: (56, 64, 72)
        case .httpProtocol: (32, 40, 56)
        case .status: (56, 72, 80)
        case .url: (200, 320, 10_000)
        case .client: (88, 128, 200)
        case .comment: (80, 160, 400)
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
        if self == .httpProtocol { return NSAttributedString(string: "HTTP", attributes: attributes) }
        guard self == .glyph else { return NSAttributedString(string: title, attributes: attributes) }
        let text = NSMutableAttributedString(attributedString: FlowCellRenderer.symbolString("point.3.connected.trianglepath.dotted", size: 10, color: PWNSColor.textTertiary))
        text.addAttributes(attributes, range: NSRange(location: 0, length: text.length))
        return text
    }
}

final class FlowRowView: NSTableRowView {
    var record: FlowRecord?

    override func accessibilityLabel() -> String? {
        record.map(FlowCellRenderer.rowAccessibilityLabel)
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .row }

    var isAlternate = false {
        didSet { if oldValue != isAlternate { needsDisplay = true } }
    }

    var mark: NSColor? {
        didSet { if oldValue != mark { needsDisplay = true } }
    }

    private var windowFocused: Bool { window?.isKeyWindow ?? false }

    override func drawBackground(in dirtyRect: NSRect) {
        (isAlternate ? PWNSColor.surfaceAlt : PWNSColor.surface).setFill()
        dirtyRect.fill()
        if let mark {
            mark.withAlphaComponent(0.12).setFill()
            bounds.fill(using: .sourceOver)
            mark.setFill()
            NSRect(x: 0, y: 0, width: 2, height: bounds.height).fill()
        }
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

final class FlowNSTableView: NSTableView {
    var onCopy: (() -> Void)?
    var onTab: ((Bool) -> Void)?

    override func insertTab(_ sender: Any?) {
        if let onTab { onTab(true) } else { super.insertTab(sender) }
    }

    override func insertBacktab(_ sender: Any?) {
        if let onTab { onTab(false) } else { super.insertBacktab(sender) }
    }

    @objc func copy(_ sender: Any?) {
        onCopy?()
    }

    override func cancelOperation(_ sender: Any?) {
        if selectedRowIndexes.isEmpty {
            super.cancelOperation(sender)
        } else {
            deselectAll(sender)
        }
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) { return selectedRow >= 0 }
        return super.validateUserInterfaceItem(item)
    }
}

struct FlowTableView: NSViewRepresentable {
    let model: WorkspaceModel
    let rows: [FlowRecord]
    @Binding var selection: UUID?
    let scrollRequest: Int
    let onAtBottomChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let table = FlowNSTableView()
        table.style = .plain
        table.rowHeight = PWMetrics.rowHeight
        table.intercellSpacing = NSSize(width: 8, height: 0)
        table.usesAlternatingRowBackgroundColors = false
        table.gridStyleMask = []
        table.backgroundColor = PWNSColor.surface
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.selectionHighlightStyle = .regular
        table.setAccessibilityLabel("Danh sách flow")
        for column in FlowColumn.allCases {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            let widths = column.widths
            tableColumn.minWidth = widths.min
            tableColumn.maxWidth = widths.max
            tableColumn.width = widths.ideal
            tableColumn.resizingMask = column == .url ? [.autoresizingMask, .userResizingMask] : (column == .glyph ? [] : .userResizingMask)
            tableColumn.headerCell.attributedStringValue = column.headerTitle
            tableColumn.headerCell.alignment = column.headerAlignment
            tableColumn.headerToolTip = column == .glyph ? "Đường đi" : (column == .httpProtocol ? "Giao thức HTTP" : nil)
            tableColumn.isHidden = column == .comment
            table.addTableColumn(tableColumn)
        }
        table.autosaveName = "mercury.flowTable.columns"
        table.autosaveTableColumns = true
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
            let headerMenu = NSMenu()
            headerMenu.delegate = self
            table.headerView?.menu = headerMenu
            (table as? FlowNSTableView)?.onCopy = { [weak self] in self?.copy(.url, clicked: nil) }
            (table as? FlowNSTableView)?.onTab = { [weak self] forward in
                self?.parent?.model.requestFocus(forward ? .detail : .sidebar)
            }
            parent?.model.focusTable = { [weak table] in
                guard let table else { return }
                table.window?.makeFirstResponder(table)
            }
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
            refreshRowViews()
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
            if let selection, table.selectedRowIndexes.count > 1, table.selectedRowIndexes.contains(where: { rows.indices.contains($0) && rows[$0].id == selection }) {
                return
            }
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
                if table.selectedRow != target || table.selectedRowIndexes.count != 1 {
                    table.selectRowIndexes(IndexSet(integer: target), byExtendingSelection: false)
                    table.scrollRowToVisible(target)
                }
            } else if table.selectedRow != -1 {
                table.deselectAll(nil)
            }
            syncing = false
        }

        private func refreshRowViews() {
            table?.enumerateAvailableRowViews { rowView, row in
                guard let rowView = rowView as? FlowRowView, rows.indices.contains(row) else { return }
                rowView.isAlternate = row % 2 == 1
                rowView.mark = rows[row].annotation.mark.map(SessionFiles.markColor)
                rowView.record = rows[row]
            }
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
            view.mark = rows.indices.contains(row) ? rows[row].annotation.mark.map(SessionFiles.markColor) : nil
            view.record = rows.indices.contains(row) ? rows[row] : nil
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
            let ids = Set(table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil })
            if let model = parent?.model, model.selectedIDs != ids { model.selectedIDs = ids }
            if parent?.selection != id { parent?.selection = id }
        }

        func tableViewColumnDidResize(_ notification: Notification) {
            guard let column = notification.userInfo?["NSTableColumn"] as? NSTableColumn, column.identifier.rawValue != FlowColumn.url.rawValue else { return }
            fitColumns()
        }

        @objc func fitColumns() {
            guard let table, let scroll, let url = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(FlowColumn.url.rawValue)) else { return }
            let visibleColumns = table.tableColumns.filter { !$0.isHidden }
            let others = visibleColumns.filter { $0 !== url }.reduce(CGFloat(0)) { $0 + $1.width }
            let spacing = table.intercellSpacing.width * CGFloat(visibleColumns.count)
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
            guard let table, let model = parent?.model else { return }
            if menu === table.headerView?.menu {
                for column in FlowColumn.toggleable {
                    guard let tableColumn = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(column.rawValue)) else { continue }
                    let item = ClosureMenuItem(column.title) { [weak self] in
                        tableColumn.isHidden.toggle()
                        self?.fitColumns()
                    }
                    item.state = tableColumn.isHidden ? .off : .on
                    menu.addItem(item)
                }
                return
            }
            guard rows.indices.contains(table.clickedRow) else { return }
            let record = rows[table.clickedRow]
            let ids = model.targetIDs(clicked: record.id)
            let count = ids.count
            menu.addItem(ClosureMenuItem("Copy cURL", key: "c", modifiers: [.command, .shift]) { [weak self] in self?.copy(.curl, clicked: record.id) })
            let codeMenu = NSMenu()
            for language in CodeLanguage.allCases {
                codeMenu.addItem(ClosureMenuItem(language.title) { [weak self] in self?.copy(.code(language), clicked: record.id) })
            }
            let codeItem = NSMenuItem(title: "Copy dưới dạng…", action: nil, keyEquivalent: "")
            codeItem.submenu = codeMenu
            codeItem.isEnabled = !record.isConnect
            menu.addItem(codeItem)
            menu.addItem(ClosureMenuItem("Copy URL") { [weak self] in self?.copy(.url, clicked: record.id) })
            menu.addItem(ClosureMenuItem("Copy request headers") { [weak self] in self?.copy(.requestHeaders, clicked: record.id) })
            let body = ClosureMenuItem("Copy response body") { [weak self] in self?.copy(.responseBody, clicked: record.id) }
            body.isEnabled = record.flow.response != nil
            menu.addItem(body)
            if model.compose != nil || model.compare != nil {
                menu.addItem(.separator())
                let resend = ClosureMenuItem(count > 1 ? "Gửi lại " + String(count) + " flow" : "Gửi lại", key: "r") { model.repeatFlows(ids) }
                resend.isEnabled = model.compose != nil && !record.isConnect
                menu.addItem(resend)
                let composeItem = ClosureMenuItem("Soạn từ flow này…") { model.composeFrom(record.id) }
                composeItem.isEnabled = model.compose != nil && !record.isConnect
                menu.addItem(composeItem)
                let compareItem = ClosureMenuItem("So sánh 2 flow") { model.compareFlows(ids) }
                compareItem.isEnabled = model.canCompare(ids)
                menu.addItem(compareItem)
            }
            menu.addItem(.separator())
            let pinned = ids.allSatisfy { model.store.record(id: $0)?.annotation.pinned == true }
            menu.addItem(ClosureMenuItem(pinned ? "Bỏ ghim" : "Ghim", key: "d") { model.togglePin(ids) })
            let markMenu = NSMenu()
            for mark in FlowMark.allCases {
                let item = ClosureMenuItem(mark.title) { model.setMark(ids, mark) }
                item.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?.withSymbolConfiguration(.init(paletteColors: [SessionFiles.markColor(mark)]))
                item.state = record.annotation.mark == mark ? .on : .off
                markMenu.addItem(item)
            }
            markMenu.addItem(.separator())
            markMenu.addItem(ClosureMenuItem("Bỏ màu") { model.setMark(ids, nil) })
            let markItem = NSMenuItem(title: "Tô màu", action: nil, keyEquivalent: "")
            markItem.submenu = markMenu
            menu.addItem(markItem)
            menu.addItem(ClosureMenuItem(record.annotation.comment == nil ? "Thêm ghi chú…" : "Sửa ghi chú…") { model.beginComment(record.id) })
            if let rules = model.rulesModel, !model.isReadOnly {
                menu.addItem(.separator())
                let local = ClosureMenuItem("Map Local từ flow này") {
                    do {
                        let rule = try rules.mapLocal(from: record)
                        model.flash("Đã tạo rule " + rule.name + ". Request kế tiếp sẽ nhận response này.")
                        model.openRules?()
                    } catch {
                        model.flash("Không tạo được Map Local: " + error.localizedDescription)
                    }
                }
                local.isEnabled = record.flow.response != nil && !record.isConnect
                menu.addItem(local)
                let remote = ClosureMenuItem("Map Remote…") {
                    rules.beginNew(.mapRemote, prefill: RulesModel.urlWithoutQuery(record), method: record.flow.request.method)
                    model.openRules?()
                }
                remote.isEnabled = !record.isConnect
                menu.addItem(remote)
                let breakpoint = ClosureMenuItem("Breakpoint cho URL này") {
                    rules.beginBreakpoint(for: record)
                    model.openRules?()
                }
                breakpoint.isEnabled = !record.isConnect
                menu.addItem(breakpoint)
                let script = ClosureMenuItem("Script cho URL này") {
                    rules.beginScript(for: record)
                    model.openRules?()
                }
                script.isEnabled = !record.isConnect
                menu.addItem(script)
                menu.addItem(ClosureMenuItem("Chặn " + record.host) {
                    rules.blockHost(record.host)
                    model.flash("Đã chặn " + record.host + ". Áp dụng cho request mới.")
                })
                menu.addItem(ClosureMenuItem("Chỉ ghi " + record.host) {
                    rules.recordOnlyHost(record.host)
                    model.flash("Chỉ ghi " + record.host + ". Traffic khác vẫn đi qua nhưng không được ghi.")
                })
            }
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(count > 1 ? "Xuất HAR " + String(count) + " flow…" : "Xuất HAR flow này…") {
                if !model.selectedIDs.contains(record.id) { model.selectedIDs = [record.id] }
                SessionFiles.export(model, scope: .selected, suggestedName: SessionFiles.defaultName())
            })
            if record.isTunnel && !model.isReadOnly {
                menu.addItem(.separator())
                menu.addItem(ClosureMenuItem("Bật giải mã cho " + record.host) {
                    Task { await model.enableDecryption(for: record.host) }
                })
            }
        }

        func copy(_ kind: CopyKind, clicked: UUID?) {
            guard let model = parent?.model else { return }
            let records = model.targetIDs(clicked: clicked).compactMap { model.store.record(id: $0) }
            FlowClipboard.copy(kind, records: records, model: model)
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
                model: model,
                rows: model.visible,
                selection: $model.selection,
                scrollRequest: scrollRequest,
                onAtBottomChange: { atBottom in
                    if atBottom { model.acknowledgeNewFlows() }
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
