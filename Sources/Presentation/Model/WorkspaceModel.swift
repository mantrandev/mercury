import Domain
import Darwin
import Foundation
import Observation
import os

public enum ProxyState: Equatable, Sendable {
    case starting
    case running(host: String, port: Int)
    case failed(String)
    case stopped
}

public struct ConnectionSummary: Equatable, Sendable {
    public let flowCount: Int
    public let firstNumber: Int
    public var position = 1
}

public struct HostCount: Identifiable, Equatable, Sendable {
    public var id: String { host }
    public let host: String
    public let count: Int
}

public struct AppGroup: Identifiable, Equatable, Sendable {
    public var id: String { key }
    public let key: String
    public let name: String
    public let iconPath: String?
    public var isRemoteDevice = false
    public let count: Int
    public let errorCount: Int
    public let domains: [HostCount]
}

public struct DomainGroup: Identifiable, Equatable, Sendable {
    public var id: String { domain }
    public let domain: String
    public let count: Int
    public let errorCount: Int
    public let hosts: [HostCount]
}

public typealias ProxyServerFactory = @MainActor ([String]) -> any ProxyServer

public struct CertificateInfo: Equatable, Sendable {
    public var fileURL: URL?
    public var error: String?

    public init(fileURL: URL?, error: String?) {
        self.fileURL = fileURL
        self.error = error
    }
}

@Observable
@MainActor
public final class WorkspaceModel {
    private static let logger = Logger(subsystem: "proxy_woman", category: "Workspace")

    public internal(set) var store: FlowStore
    public private(set) var visible: [FlowRecord] = []
    public private(set) var domainGroups: [DomainGroup] = []
    public private(set) var appGroups: [AppGroup] = []
    public private(set) var errorCount = 0
    public private(set) var tunnelCount = 0
    public private(set) var sidebarTotal = 0
    public private(set) var isRecording = true
    public private(set) var skippedWhilePaused = 0
    public private(set) var newFlowCount = 0
    public var proxyState: ProxyState = .stopped
    public private(set) var sslPatterns: [String] = []
    public internal(set) var notice: String?
    public var certificate: CertificateInfo?
    public var systemProxy: SystemProxyModel?
    public var rulesModel: RulesModel?
    public private(set) var breakpointQueue: [BreakpointHit] = []
    public private(set) var liveMessages: [UUID: [WebSocketMessage]] = [:]
    @ObservationIgnored public var webSocketLimit = 5000
    @ObservationIgnored private var pendingMessages: [(UUID, WebSocketMessage)] = []
    @ObservationIgnored private var messageFlush: Task<Void, Never>?
    @ObservationIgnored private var messageTask: Task<Void, Never>?
    @ObservationIgnored public var breakpointTimeout: Duration = .seconds(300)
    @ObservationIgnored private var hitDeadlines: [UUID: Date] = [:]
    @ObservationIgnored private var pausedFlowIDs: Set<UUID> = []
    @ObservationIgnored private var hitTask: Task<Void, Never>?
    @ObservationIgnored public var openBreakpoints: (() -> Void)?
    @ObservationIgnored public var openRules: (() -> Void)?
    public private(set) var currentRules = RuleSet()
    public var selectedIDs: Set<UUID> = []
    public var savedFilters: [SavedFilter] = []
    public var compose: ComposeModel?
    public var compare: CompareModel?
    public var network: NetworkModel?
    public var devices: DevicesModel?
    public var remoteAccess: RemoteAccessModel?
    public var onboardingPresented = false
    @ObservationIgnored public var focusedRegion: FocusRegion?
    public internal(set) var focusRequest: FocusRequest?
    @ObservationIgnored public var focusTable: (() -> Void)?
    public internal(set) var currentRemoteAccess = RemoteAccessSettings()
    @ObservationIgnored var remoteTask: Task<Void, Never>?
    @ObservationIgnored var evictedSinceRelief = (count: 0, bytes: 0)
    @ObservationIgnored public var memoryRelief: @Sendable () -> Void = { _ = malloc_zone_pressure_relief(nil, 0) }
    @ObservationIgnored public var processFootprint: @Sendable () -> Int = { WorkspaceModel.currentFootprint() }
    @ObservationIgnored public var footprintHeadroom = 96 * 1024 * 1024
    public internal(set) var currentNetwork = NetworkSettings()
    @ObservationIgnored var composeTargets: [ComposeTarget] = []
    @ObservationIgnored public var onSavedFiltersChanged: (([SavedFilter]) -> Void)?
    public var archiver: SessionArchiver?
    public internal(set) var documentName: String?
    public var commentDraft: CommentDraft?
    public internal(set) var pinnedCount = 0
    @ObservationIgnored public var onPatternsChanged: (([String]) -> Void)?
    public var selection: FlowRecord.ID?
    public private(set) var currentScope: SidebarScope = .all
    public private(set) var filterIsActive = false
    public var searchFieldText = "" {
        didSet {
            if filter.searchText != searchFieldText { filter.searchText = searchFieldText }
        }
    }
    public var filter = FilterState() {
        didSet {
            guard filter != oldValue else { return }
            if filter.searchText != searchFieldText { scheduleSearchFieldSync() }
            let scope = filter.scope
            if scope != currentScope { currentScope = scope }
            if filter.isActive != filterIsActive { filterIsActive = filter.isActive }
            if filter.tokens == oldValue.tokens {
                scheduleSearch()
            } else {
                searchTask?.cancel()
                searchTask = nil
                recomputeVisible()
            }
        }
    }


    @ObservationIgnored private var pending: [FlowEvent] = []
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var consumeTask: Task<Void, Never>?
    @ObservationIgnored private let batchInterval: Duration
    @ObservationIgnored private var proxyServer: (any ProxyServer)?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private let searchDebounce: Duration
    @ObservationIgnored private var lastSidebarRefresh: ContinuousClock.Instant?
    @ObservationIgnored private var sidebarTask: Task<Void, Never>?
    @ObservationIgnored private let sidebarInterval: Duration = .milliseconds(500)
    @ObservationIgnored private var serverFactory: ProxyServerFactory?
    @ObservationIgnored private var listenHost = "127.0.0.1"
    @ObservationIgnored private var listenPort = 9091

    public init(store: FlowStore = FlowStore(), batchInterval: Duration = .milliseconds(150), searchDebounce: Duration = .milliseconds(150)) {
        self.store = store
        self.batchInterval = batchInterval
        self.searchDebounce = searchDebounce
    }

    private func scheduleSearchFieldSync() {
        Task { @MainActor [weak self] in
            guard let self, self.searchFieldText != self.filter.searchText else { return }
            self.searchFieldText = self.filter.searchText
        }
    }

    public func applyFilterNow(_ next: FilterState) {
        filter = next
        searchTask?.cancel()
        searchTask = nil
        recomputeVisible()
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        let delay = searchDebounce
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            self.searchTask = nil
            self.recomputeVisible()
        }
    }

    public var selectedRecord: FlowRecord? {
        selection.flatMap { store.record(id: $0) }
    }

    public var totalCount: Int { store.count }

    public func connectionSummary(for record: FlowRecord) -> ConnectionSummary {
        var count = 0
        var first = record.number
        var position = 1
        for candidate in store.records where candidate.flow.connectionID == record.flow.connectionID {
            count += 1
            first = min(first, candidate.number)
            if candidate.number < record.number { position += 1 }
        }
        return ConnectionSummary(flowCount: max(count, 1), firstNumber: first, position: position)
    }

    public func start(patterns: [String], host: String, port: Int, factory: @escaping ProxyServerFactory) {
        sslPatterns = patterns
        serverFactory = factory
        listenHost = host
        listenPort = port
        Task { await launch() }
    }

    private func launch() async {
        guard let serverFactory else { return }
        let server = serverFactory(sslPatterns)
        proxyServer = server
        proxyState = .starting
        consume(server.events)
        consumeHits(server.breakpointHits)
        consumeWebSocket(server.webSocketMessages)
        consumeRemoteRequests(server.remoteAccessRequests)
        do {
            let bound = try await server.start(host: listenHost, port: listenPort)
            if currentRules != RuleSet() { await server.updateRules(currentRules) }
            if currentNetwork != NetworkSettings() { await server.updateNetworkSettings(currentNetwork) }
            if currentRemoteAccess != RemoteAccessSettings() { await server.updateRemoteAccess(currentRemoteAccess) }
            proxyState = .running(host: listenHost, port: bound)
            Self.logger.notice("proxy listening on \(self.listenHost, privacy: .public):\(bound) patterns=\(self.sslPatterns.count)")
        } catch {
            proxyState = .failed("Cổng \(listenPort) đang bận hoặc không mở được")
            Self.logger.error("proxy start failed: \(String(describing: error), privacy: .public)")
        }
    }

    public func enableDecryption(for host: String) async {
        await enableDecryption(hosts: [host], label: host.lowercased())
    }

    public func enableDecryption(forApp key: String) async {
        let hosts = Set(store.records.filter { $0.appKey == key && $0.isTunnel }.map(\.host)).sorted()
        let name = store.records.first { $0.appKey == key }?.appName ?? key
        await enableDecryption(hosts: hosts, label: String(hosts.count) + " domain của " + name)
    }

    public func tunneledHostCount(forApp key: String) -> Int {
        Set(store.records.filter { $0.appKey == key && $0.isTunnel }.map(\.host)).count
    }

    private func enableDecryption(hosts: [String], label: String) async {
        let added = hosts.map { $0.lowercased() }.filter { !$0.isEmpty && !sslPatterns.contains($0) }
        guard !added.isEmpty else {
            notice = "Đã bật giải mã cho " + label + ". Áp dụng cho kết nối mới."
            return
        }
        sslPatterns.append(contentsOf: added)
        onPatternsChanged?(sslPatterns)
        await proxyServer?.updateSSLHostPatterns(sslPatterns)
        notice = "Đã bật giải mã cho " + label + ". Áp dụng cho kết nối mới."
        Self.logger.notice("ssl proxying enabled for \(added.joined(separator: ","), privacy: .public)")
    }

    public func consumeWebSocket(_ stream: AsyncStream<(flowID: UUID, message: WebSocketMessage)>) {
        messageTask?.cancel()
        messageTask = Task { [weak self] in
            for await item in stream {
                guard let self else { return }
                self.enqueueMessage(item.flowID, item.message)
            }
        }
    }

    private func enqueueMessage(_ flowID: UUID, _ message: WebSocketMessage) {
        pendingMessages.append((flowID, message))
        guard messageFlush == nil else { return }
        let interval = batchInterval
        messageFlush = Task { [weak self] in
            try? await Task.sleep(for: interval)
            guard let self else { return }
            self.messageFlush = nil
            let batch = self.pendingMessages
            self.pendingMessages.removeAll(keepingCapacity: true)
            self.appendMessages(batch)
        }
    }

    public func appendMessages(_ batch: [(UUID, WebSocketMessage)]) {
        guard !batch.isEmpty else { return }
        var next = liveMessages
        for (flowID, message) in batch {
            var list = next[flowID] ?? []
            list.append(message)
            if list.count > webSocketLimit { list.removeFirst(list.count - webSocketLimit) }
            next[flowID] = list
        }
        liveMessages = next
    }

    public func messages(for id: UUID) -> [WebSocketMessage] {
        let stored = store.record(id: id)?.flow.webSocketMessages ?? []
        let live = liveMessages[id] ?? []
        guard !live.isEmpty else { return Array(stored.suffix(webSocketLimit)) }
        guard !stored.isEmpty else { return live }
        let known = Set(stored.map(\.id))
        let merged = (stored + live.filter { !known.contains($0.id) }).sorted { $0.timestamp < $1.timestamp }
        return Array(merged.suffix(webSocketLimit))
    }

    public var activeHit: BreakpointHit? { breakpointQueue.first }

    public func hitDeadline(_ id: UUID) -> Date? { hitDeadlines[id] }

    public func consumeHits(_ hits: AsyncStream<BreakpointHit>) {
        hitTask?.cancel()
        hitTask = Task { [weak self] in
            for await hit in hits {
                guard let self else { return }
                self.receive(hit)
            }
        }
    }

    public func receive(_ hit: BreakpointHit) {
        breakpointQueue.append(hit)
        hitDeadlines[hit.id] = Date().addingTimeInterval(TimeInterval(breakpointTimeout.components.seconds))
        pausedFlowIDs.insert(hit.flowID)
        if store.contains(hit.flowID) {
            store.setPaused(hit.flowID, true)
            recomputeVisible()
        }
        openBreakpoints?()
        let timeout = breakpointTimeout
        Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard let self, self.breakpointQueue.contains(where: { $0.id == hit.id }) else { return }
            await self.resolveBreakpoint(hit.id, .continueUnchanged)
        }
    }

    public func resolveBreakpoint(_ id: UUID, _ decision: BreakpointDecision) async {
        guard let index = breakpointQueue.firstIndex(where: { $0.id == id }) else { return }
        let hit = breakpointQueue.remove(at: index)
        hitDeadlines[id] = nil
        if !breakpointQueue.contains(where: { $0.flowID == hit.flowID }) {
            pausedFlowIDs.remove(hit.flowID)
            store.setPaused(hit.flowID, false)
            recomputeVisible()
        }
        await proxyServer?.resolveBreakpoint(id, decision)
    }

    var activeServer: (any ProxyServer)? { proxyServer }

    public func updateRules(_ ruleSet: RuleSet) async {
        currentRules = ruleSet
        await proxyServer?.updateRules(ruleSet)
    }

    public func dismissNotice() {
        notice = nil
    }

    public func stop() async {
        consumeTask?.cancel()
        try? await proxyServer?.stop()
        proxyServer = nil
        proxyState = .stopped
    }

    public func consume(_ events: AsyncStream<FlowEvent>) {
        consumeTask?.cancel()
        consumeTask = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                self.enqueue(event)
            }
        }
    }

    private func enqueue(_ event: FlowEvent) {
        pending.append(event)
        guard flushTask == nil else { return }
        let interval = batchInterval
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: interval)
            guard let self else { return }
            self.flushTask = nil
            let batch = self.pending
            self.pending.removeAll(keepingCapacity: true)
            self.ingest(batch)
        }
    }

    public func ingest(_ events: [FlowEvent]) {
        guard !events.isEmpty else { return }
        var changes = store.apply(batch: events, allowInsert: isRecording)
        if store.lastEvictedCount > 0 { noteEviction() }
        if store.totalBytes > store.maxBytes / 10 * 8 {
            let excess = processFootprint() - store.maxBytes - footprintHeadroom
            if store.trim(freeing: min(excess, store.totalBytes - store.maxBytes / 2)) > 0 {
                changes = changes.map { change in
                    if case .inserted(let id) = change, !store.contains(id) { return .ignored }
                    if case .updated(let id) = change, !store.contains(id) { return .ignored }
                    return change
                }
                noteEviction()
            }
        }
        var newMatching = 0
        for (event, change) in zip(events, changes) {
            switch change {
            case .inserted(let id):
                if let record = store.record(id: id), filter.matches(record) { newMatching += 1 }
                logCompleted(event)
            case .updated:
                logCompleted(event)
            case .ignored:
                if !isRecording, case .completed(let flow) = event, !store.contains(flow.id) {
                    skippedWhilePaused += 1
                }
            }
        }
        if !pausedFlowIDs.isEmpty {
            for case .inserted(let id) in changes where pausedFlowIDs.contains(id) {
                store.setPaused(id, true)
            }
        }
        if newMatching > 0 { newFlowCount += newMatching }
        if let selection, !store.contains(selection) { self.selection = nil }
        applyIncrementally(changes)
        if !composeTargets.isEmpty { selectComposed(changes) }
    }

    static let reliefBytes = 50 * 1024 * 1024

    nonisolated public static func currentFootprint() -> Int {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? Int(usage.ri_phys_footprint) : 0
    }

    func noteEviction() {
        evictedSinceRelief.count += store.lastEvictedCount
        evictedSinceRelief.bytes += store.lastEvictedBytes
        if !liveMessages.isEmpty {
            let stale = liveMessages.keys.filter { !store.contains($0) }
            for id in stale { liveMessages[id] = nil }
        }
        guard evictedSinceRelief.bytes > Self.reliefBytes || evictedSinceRelief.count * 20 > store.maxFlows else { return }
        evictedSinceRelief = (0, 0)
        memoryRelief()
    }

    private func applyIncrementally(_ changes: [FlowStore.Change]) {
        guard filter.isActive else {
            visible = store.records
            scheduleSidebarRefresh()
            return
        }
        var next = visible
        let firstNumber = store.records.first?.number ?? Int.max
        let dropped = next.prefix { $0.number < firstNumber }.count
        if dropped > 0 { next.removeFirst(dropped) }
        var seen = Set<UUID>()
        for change in changes {
            guard case .updated(let id) = change, seen.insert(id).inserted, let record = store.record(id: id) else { continue }
            let position = Self.insertionIndex(of: record.number, in: next)
            let present = position < next.count && next[position].number == record.number
            let matches = filter.matches(record)
            if present && matches {
                next[position] = record
            } else if present {
                next.remove(at: position)
            } else if matches {
                next.insert(record, at: position)
            }
        }
        for change in changes {
            guard case .inserted(let id) = change, let record = store.record(id: id), filter.matches(record) else { continue }
            if let last = next.last, last.number >= record.number { continue }
            next.append(record)
        }
        visible = next
        scheduleSidebarRefresh()
    }

    nonisolated static func filtered(_ records: [FlowRecord], by filter: FilterState) -> [FlowRecord] {
        let count = records.count
        let chunks = min(ProcessInfo.processInfo.activeProcessorCount, 8)
        guard count >= 2048, chunks > 1 else { return records.filter(filter.matches) }
        let size = (count + chunks - 1) / chunks
        let results = OSAllocatedUnfairLock(initialState: [[FlowRecord]](repeating: [], count: chunks))
        DispatchQueue.concurrentPerform(iterations: chunks) { index in
            let start = index * size
            let end = min(start + size, count)
            guard start < end else { return }
            let part = records[start..<end].filter(filter.matches)
            results.withLock { $0[index] = part }
        }
        return Array(results.withLock { $0 }.joined())
    }

    static func insertionIndex(of number: Int, in records: [FlowRecord]) -> Int {
        var low = 0
        var high = records.count
        while low < high {
            let mid = (low + high) / 2
            if records[mid].number < number { low = mid + 1 } else { high = mid }
        }
        return low
    }

    private func logCompleted(_ event: FlowEvent) {
        guard case .completed(let flow) = event else { return }
        let status = flow.response.map { String($0.statusCode) } ?? flow.reason.rawValue
        Self.logger.notice("flow completed \(flow.request.method, privacy: .public) \(flow.request.url.host ?? "-", privacy: .public) \(status, privacy: .public) total=\(self.store.count)")
    }

    func updateAnnotations(_ ids: [UUID], _ change: (inout FlowAnnotation) -> Void) {
        for id in ids { store.annotate(id, change) }
        recomputeVisible()
        refreshSidebar()
    }

    public func toggleRecording() {
        isRecording.toggle()
        if isRecording { skippedWhilePaused = 0 }
    }

    public func clearSession() {
        liveMessages = [:]
        store.removeAll()
        selection = nil
        newFlowCount = 0
        skippedWhilePaused = 0
        recomputeVisible()
    }

    public func acknowledgeNewFlows() {
        if newFlowCount != 0 { newFlowCount = 0 }
    }

    public func recomputeVisible() {
        let records = store.records
        visible = filter.isActive ? Self.filtered(records, by: filter) : records
        if let selection, !isVisible(selection) { self.selection = nil }
        if !selectedIDs.isEmpty {
            let kept = selectedIDs.filter(isVisible)
            if kept != selectedIDs { selectedIDs = kept }
        }
        scheduleSidebarRefresh()
    }

    public func isVisible(_ id: FlowRecord.ID) -> Bool {
        guard let record = store.record(id: id) else { return false }
        let index = Self.insertionIndex(of: record.number, in: visible)
        return index < visible.count && visible[index].id == id
    }

    private func scheduleSidebarRefresh() {
        let now = ContinuousClock.now
        if let last = lastSidebarRefresh, now - last < sidebarInterval {
            guard sidebarTask == nil else { return }
            sidebarTask = Task { [weak self] in
                guard let self else { return }
                try? await Task.sleep(until: last + self.sidebarInterval, clock: .continuous)
                self.sidebarTask = nil
                self.refreshSidebar()
            }
            return
        }
        refreshSidebar()
    }

    public func refreshSidebar() {
        lastSidebarRefresh = .now
        let records = store.records
        var domains: [String: (count: Int, errors: Int, hosts: [String: Int])] = [:]
        var apps: [String: (name: String, icon: String?, count: Int, errors: Int, domains: [String: Int], remote: Bool)] = [:]
        var errors = 0
        var tunnels = 0
        for record in records {
            let failing = record.isError || record.statusClass == .serverError
            if failing { errors += 1 }
            if record.isTunnel { tunnels += 1 }
            var entry = domains[record.rootDomain] ?? (0, 0, [:])
            entry.count += 1
            if failing { entry.errors += 1 }
            entry.hosts[record.host, default: 0] += 1
            domains[record.rootDomain] = entry
            if let key = record.appKey {
                var app = apps[key] ?? (record.appName ?? key, record.remoteIP == nil ? record.flow.client.flatMap(ClientDisplay.iconPath) : nil, 0, 0, [:], record.remoteIP != nil)
                app.count += 1
                if failing { app.errors += 1 }
                app.domains[record.rootDomain, default: 0] += 1
                apps[key] = app
            }
        }
        let appList = apps
            .map { key, entry in
                AppGroup(
                    key: key,
                    name: entry.name,
                    iconPath: entry.icon,
                    isRemoteDevice: entry.remote,
                    count: entry.count,
                    errorCount: entry.errors,
                    domains: entry.domains.map { HostCount(host: $0.key, count: $0.value) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.host < $1.host }
                )
            }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
        if appList != appGroups { appGroups = appList }
        let pins = records.reduce(0) { $0 + ($1.annotation.pinned ? 1 : 0) }
        if pinnedCount != pins { pinnedCount = pins }
        if errorCount != errors { errorCount = errors }
        if tunnelCount != tunnels { tunnelCount = tunnels }
        if sidebarTotal != records.count { sidebarTotal = records.count }
        let groups = domains
            .map { domain, entry in
                DomainGroup(
                    domain: domain,
                    count: entry.count,
                    errorCount: entry.errors,
                    hosts: entry.hosts.map { HostCount(host: $0.key, count: $0.value) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.host < $1.host }
                )
            }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.domain < $1.domain }
        if groups != domainGroups { domainGroups = groups }
    }
}
