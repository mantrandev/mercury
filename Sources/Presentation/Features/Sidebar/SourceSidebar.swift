import AppKit
import SwiftUI

struct SidebarRow<Icon: View>: View {
    let title: String
    let count: Int
    var errorCount = 0
    var selected = false
    var indent: CGFloat = 0
    var fontSize: CGFloat = 13
    var disclosure: Bool?
    var reservesDisclosure = false
    var onDisclosure: () -> Void = {}
    var showsCount = true
    @ViewBuilder var icon: Icon
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: PWSpace.s2) {
                icon
                    .frame(width: 16)
                    .foregroundStyle(selected ? PWColor.textOnAccent : PWColor.textSecondary)
                Text(verbatim: title)
                    .font(.system(size: fontSize))
                    .foregroundStyle(selected ? PWColor.textOnAccent : (count == 0 ? PWColor.textSecondary : PWColor.textPrimary))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: PWSpace.s1)
                if errorCount > 0 {
                    HStack(spacing: PWSpace.half) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9))
                        Text(verbatim: String(errorCount)).font(.system(size: 11).monospacedDigit())
                    }
                    .foregroundStyle(selected ? PWColor.textOnAccent : PWColor.error)
                    .help(String("\(errorCount) flow lỗi"))
                }
                if showsCount {
                    Text(verbatim: CountFormat.string(count))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(selected ? PWColor.textOnAccent : PWColor.textTertiary)
                }
                if disclosure != nil || reservesDisclosure {
                    Group {
                        if let disclosure {
                            Image(systemName: disclosure ? "chevron.down" : "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .frame(width: 16, height: 28)
                                .contentShape(Rectangle())
                                .onTapGesture(perform: onDisclosure)
                                .accessibilityLabel(Text(disclosure ? "Thu gọn" : "Mở rộng"))
                                .accessibilityAddTraits(.isButton)
                                .accessibilityAction(.default, onDisclosure)
                        } else {
                            Color.clear
                        }
                    }
                    .frame(width: 10)
                    .foregroundStyle(selected ? PWColor.textOnAccent : PWColor.textTertiary)
                }
            }
            .padding(.leading, PWSpace.s2 + indent)
            .padding(.trailing, PWSpace.s2)
            .frame(height: 28)
            .background {
                RoundedRectangle(cornerRadius: PWRadius.control)
                    .fill(selected ? PWColor.accentFill : Color.clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: showsCount ? "\(title), \(count) flow" : title))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct SourceSidebar: View {
    @Bindable var model: WorkspaceModel
    @State private var expandedApps: Set<String> = []
    @State private var expandedDomains: Set<String> = []
    @State private var domainsOpen = false
    @State private var naming: SavedFilterNaming?
    @State private var nameDraft = ""

    private func symbol(_ name: String, size: CGFloat = 13) -> some View {
        Image(systemName: name).font(.system(size: size))
    }

    private func select(_ scope: SidebarScope) {
        model.filter.scope = scope
    }

    private func header(_ text: String) -> some View {
        Text(verbatim: text)
            .font(PWFont.sectionHeader)
            .foregroundStyle(PWColor.textTertiary)
            .padding(.leading, PWSpace.s2)
            .padding(.top, PWSpace.s4)
            .padding(.bottom, PWSpace.s1)
    }

    @ViewBuilder
    private func appIcon(_ path: String?) -> some View {
        if let path, let icon = AppIconCache.icon(path: path) {
            Image(nsImage: icon).resizable().frame(width: 16, height: 16)
        } else {
            symbol("app")
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header("Phiên")
                SidebarRow(title: "Tất cả", count: model.sidebarTotal, selected: model.currentScope == .all, icon: { symbol("tray.full") }) { select(.all) }
                SidebarRow(title: "Đã ghim", count: model.pinnedCount, selected: model.currentScope == .pinned, icon: { symbol("pin") }) { select(.pinned) }
                if !model.savedFilters.isEmpty || model.filterIsActive {
                    header("Bộ lọc đã lưu")
                    SavedFiltersSection(model: model) { saved in
                        nameDraft = saved.name
                        naming = .rename(saved.id)
                    } onSaveCurrent: {
                        nameDraft = SavedFilter.defaultName(for: model.filter)
                        naming = .new
                    }
                }
                header("Cần chú ý")
                SidebarRow(title: "Lỗi", count: model.errorCount, selected: model.currentScope == .errors, icon: { symbol("exclamationmark.triangle") }) { select(.errors) }
                SidebarRow(title: "Tunnel", count: model.tunnelCount, selected: model.currentScope == .tunnels, icon: { symbol("lock") }) { select(.tunnels) }
                if !model.appGroups.isEmpty {
                    header("Ứng dụng")
                    ForEach(model.appGroups) { app in
                        let open = expandedApps.contains(app.key)
                        SidebarRow(
                            title: app.name,
                            count: app.count,
                            errorCount: app.errorCount,
                            selected: model.currentScope == .app(app.key),
                            disclosure: app.domains.isEmpty ? nil : open,
                            reservesDisclosure: true,
                            onDisclosure: { toggle(&expandedApps, app.key) },
                            icon: {
                                if app.isRemoteDevice {
                                    symbol("iphone")
                                } else {
                                    appIcon(app.iconPath)
                                }
                            }
                        ) { select(.app(app.key)) }
                        if open {
                            ForEach(app.domains) { domain in
                                SidebarRow(
                                    title: domain.host,
                                    count: domain.count,
                                    selected: model.currentScope == .appDomain(app.key, domain.host),
                                    indent: 24,
                                    fontSize: 12,
                                    reservesDisclosure: true,
                                    icon: { symbol("globe", size: 12).foregroundStyle(PWColor.textTertiary) }
                                ) { select(.appDomain(app.key, domain.host)) }
                            }
                        }
                    }
                }
                header("Domain")
                SidebarRow(
                    title: "Tất cả domain",
                    count: model.domainGroups.count,
                    disclosure: model.domainGroups.isEmpty ? nil : domainsOpen,
                    reservesDisclosure: true,
                    onDisclosure: { domainsOpen.toggle() },
                    icon: { symbol("globe") }
                ) { domainsOpen.toggle() }
                if domainsOpen {
                    ForEach(model.domainGroups) { group in
                        let open = expandedDomains.contains(group.domain)
                        SidebarRow(
                            title: group.domain,
                            count: group.count,
                            errorCount: group.errorCount,
                            selected: model.currentScope == .domain(group.domain),
                            indent: 24,
                            fontSize: 12,
                            disclosure: group.hosts.count > 1 ? open : nil,
                            reservesDisclosure: true,
                            onDisclosure: { toggle(&expandedDomains, group.domain) },
                            icon: { symbol("globe", size: 12).foregroundStyle(PWColor.textTertiary) }
                        ) { select(.domain(group.domain)) }
                        if open && group.hosts.count > 1 {
                            ForEach(group.hosts) { host in
                                SidebarRow(
                                    title: host.host,
                                    count: host.count,
                                    selected: model.currentScope == .host(host.host),
                                    indent: 48,
                                    fontSize: 12,
                                    reservesDisclosure: true,
                                    icon: { symbol("network", size: 11).foregroundStyle(PWColor.textTertiary) }
                                ) { select(.host(host.host)) }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, PWSpace.s2)
            .padding(.top, PWMetrics.toolbarHeight)
            .padding(.bottom, PWSpace.s3)
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(PWColor.bgSidebar)
        .sheet(isPresented: Binding { naming != nil } set: { if !$0 { naming = nil } }) {
            VStack(alignment: .leading, spacing: PWSpace.s3) {
                Text(naming == .new ? "Lưu bộ lọc" : "Đổi tên bộ lọc")
                    .font(.headline)
                TextField("Tên", text: $nameDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(commitName)
                HStack(spacing: PWSpace.s2) {
                    Spacer()
                    Button("Huỷ", role: .cancel) { naming = nil }
                        .keyboardShortcut(.cancelAction)
                    Button("Lưu", action: commitName)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(nameDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(.top, PWSpace.s1)
            }
            .padding(PWSpace.s4)
            .frame(width: 320)
            .tint(PWColor.accent)
        }
    }

    private func commitName() {
        guard !nameDraft.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        switch naming {
        case .new: model.saveCurrentFilter(name: nameDraft)
        case .rename(let id): model.renameSavedFilter(id, to: nameDraft)
        case nil: break
        }
        naming = nil
    }

    private func toggle(_ set: inout Set<String>, _ key: String) {
        if set.contains(key) { set.remove(key) } else { set.insert(key) }
    }
}

enum SavedFilterNaming: Equatable {
    case new
    case rename(UUID)
}

struct SavedFiltersSection: View {
    let model: WorkspaceModel
    let onRename: (SavedFilter) -> Void
    let onSaveCurrent: () -> Void

    var body: some View {
        ForEach(model.savedFilters) { saved in
            SidebarRow(title: saved.name, count: 0, selected: model.isCurrentFilter(saved), showsCount: false, icon: { Image(systemName: "line.3.horizontal.decrease.circle").font(.system(size: 13)) }) {
                model.applySavedFilter(saved.id)
            }
            .help(saved.filter.searchText.isEmpty ? SavedFilter.defaultName(for: saved.filter) : saved.searchText)
            .contextMenu {
                Button("Đổi tên…") { onRename(saved) }
                Button("Xoá") { model.deleteSavedFilter(saved.id) }
            }
        }
        if model.filter.isActive && !model.savedFilters.contains(where: model.isCurrentFilter) {
            SidebarRow(title: "Lưu bộ lọc hiện tại…", count: 0, showsCount: false, icon: { Image(systemName: "plus.circle").font(.system(size: 13)) }, action: onSaveCurrent)
        }
    }
}
