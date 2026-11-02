import Domain
import Foundation
import Persistence
import Testing
@testable import Presentation

@MainActor
struct RemoteAccessTests {
    private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<300 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func storeRoundTrips() throws {
        let store = RemoteAccessStore(url: FileManager.default.temporaryDirectory.appending(path: "pw-remote-\(UUID().uuidString)/remote-access.json"))
        #expect(try store.load() == RemoteAccessSettings())
        let settings = RemoteAccessSettings(isEnabled: true, allowedClients: ["192.168.1.0/24", "10.0.0.7"], requireApproval: false)
        try store.save(settings)
        #expect(try store.load() == settings)
        try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent())
    }

    @Test func validatesClientEntries() {
        for valid in ["192.168.1.7", "192.168.1.0/24", "10.0.0.0/8", "fe80::1", "2001:db8::/32"] {
            #expect(RemoteAccessModel.isValidClient(valid), "\(valid)")
        }
        for invalid in ["", "192.168.1", "300.1.1.1", "192.168.1.0/33", "host.local", "1.2.3.4/x"] {
            #expect(!RemoteAccessModel.isValidClient(invalid), "\(invalid)")
        }
    }

    @Test func approveAndDenyCallServerAndUpdateAllowList() async throws {
        let model = WorkspaceModel(batchInterval: .milliseconds(5))
        let servers = FactoryLog()
        await model.updateRemoteAccess(RemoteAccessSettings(isEnabled: true))
        model.start(patterns: [], host: "127.0.0.1", port: 0) { patterns in
            let server = FakeProxyServer()
            servers.calls.append((patterns, server))
            return server
        }
        try await waitUntil { model.proxyState == .running(host: "127.0.0.1", port: 50_000) }
        let remote = RemoteAccessModel(settings: RemoteAccessSettings(isEnabled: true), actions: RemoteAccessActions(
            persist: { _ in },
            apply: { [weak model] in await model?.updateRemoteAccess($0) },
            approve: { [weak model] in await model?.approveRemote(ip: $0) },
            deny: { [weak model] in await model?.denyRemote(ip: $0) }
        ))
        model.remoteAccess = remote
        let server = try #require(servers.calls.first?.server)
        try await waitUntil { await server.remoteUpdates.count == 1 }
        #expect(await server.remoteUpdates.first?.isEnabled == true)

        server.remoteContinuation.yield(RemoteAccessRequest(ip: "192.168.1.40"))
        server.remoteContinuation.yield(RemoteAccessRequest(ip: "192.168.1.41"))
        server.remoteContinuation.yield(RemoteAccessRequest(ip: "192.168.1.40"))
        try await waitUntil { remote.pending.count == 2 }
        #expect(remote.pending.map(\.ip) == ["192.168.1.40", "192.168.1.41"])

        await remote.approve(remote.pending[0])
        #expect(await server.approvedIPs == ["192.168.1.40"])
        #expect(remote.settings.allowedClients == ["192.168.1.40"])
        try await waitUntil { await server.remoteUpdates.last?.allowedClients == ["192.168.1.40"] }

        await remote.deny(remote.pending[0])
        #expect(await server.deniedIPs == ["192.168.1.41"])
        #expect(remote.pending.isEmpty)
        #expect(remote.settings.allowedClients == ["192.168.1.40"])

        server.remoteContinuation.yield(RemoteAccessRequest(ip: "192.168.1.40"))
        try await Task.sleep(for: .milliseconds(30))
        #expect(remote.pending.isEmpty)
        await model.stop()
    }

    @Test func remoteFlowsAreGroupedAsDevicesAndNotAllowedIsWarning() {
        func flow(_ address: String, failureCode: String? = nil, status: Int? = 200) -> Flow {
            Flow(
                request: HTTPRequestHead(method: "GET", url: URL(string: "https://api.acme.dev/x")!, headers: []),
                response: status.map { HTTPResponseHead(statusCode: $0, headers: []) },
                startedAt: Date(), duration: .milliseconds(5), requestBodyBytes: 0, responseBodyBytes: 0,
                stages: [PipelineStage(kind: .accept, outcome: .passed, detail: address)],
                reason: .decrypted, failure: failureCode == nil ? nil : "x", failureCode: failureCode
            )
        }
        let phone = FlowRecord(number: 1, flow: flow("192.168.1.40:51022"), isCompleted: true)
        #expect(phone.remoteIP == "192.168.1.40")
        #expect(phone.appKey == "device:192.168.1.40")
        #expect(phone.appName == "Thiết bị 192.168.1.40")
        #expect(FlowRecord(number: 2, flow: flow("127.0.0.1:51022 · Safari"), isCompleted: true).remoteIP == nil)
        #expect(FlowRecord(number: 3, flow: flow("[::1]:51022"), isCompleted: true).remoteIP == nil)
        #expect(FlowRecord(number: 4, flow: flow("[fe80::2]:51022"), isCompleted: true).remoteIP == "fe80::2")
        let rejected = FlowRecord(number: 5, flow: flow("192.168.1.41:5000", failureCode: "remote_not_allowed", status: nil), isCompleted: true)
        #expect(rejected.isRemoteNotAllowed)
        #expect(!rejected.isError)
        #expect(PWSemantic.status(rejected).label == "Chưa cho phép")
        let model = WorkspaceModel()
        model.ingest([phone.flow, flow("192.168.1.40:6000"), rejected.flow].map { .completed($0) })
        model.refreshSidebar()
        let devices = model.appGroups.filter(\.isRemoteDevice)
        #expect(devices.map(\.name).sorted() == ["Thiết bị 192.168.1.40", "Thiết bị 192.168.1.41"])
        #expect(devices.first { $0.key == "device:192.168.1.40" }?.count == 2)
    }
}
