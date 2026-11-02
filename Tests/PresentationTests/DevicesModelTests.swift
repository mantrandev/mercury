import Foundation
import Testing
@testable import Presentation

final class InstallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(String, URL)] = []
    func add(_ udid: String, _ file: URL) { lock.withLock { entries.append((udid, file)) } }
    var all: [(String, URL)] { lock.withLock { entries } }
}

struct InstallFailure: Error, LocalizedError {
    var errorDescription: String? { "simctl lỗi" }
}

@MainActor
struct DevicesModelTests {
    private func model(log: InstallLog, fail: Bool = false, lan: String? = "192.168.1.23") -> DevicesModel {
        DevicesModel(actions: DeviceActions(
            listSimulators: { [SimulatorInfo(udid: "U1", name: "iPhone 18 Pro", runtime: "iOS 27.0")] },
            installCertificate: { udid, file in
                if fail { throw InstallFailure() }
                log.add(udid, file)
            },
            lanAddress: { lan }
        ))
    }

    @Test func refreshListsSimulatorsAndInstallUsesCAFile() async {
        let log = InstallLog()
        let devices = model(log: log)
        devices.caFile = { URL(fileURLWithPath: "/tmp/ca.pem") }
        devices.proxyPort = { 9091 }
        await devices.refresh()
        #expect(devices.simulators.map(\.name) == ["iPhone 18 Pro"])
        #expect(devices.certificateURL == "http://pw.cert/")
        #expect(devices.proxyAddress == "192.168.1.23:9091")
        await devices.installCertificate(on: "U1")
        #expect(devices.installs["U1"] == .installed)
        #expect(log.all.map(\.0) == ["U1"])
        #expect(log.all.first?.1.path == "/tmp/ca.pem")
    }

    @Test func installReportsFailureAndMissingCA() async {
        let devices = model(log: InstallLog(), fail: true, lan: nil)
        await devices.installCertificate(on: "U1")
        #expect(devices.installs["U1"] == .failed("Chưa có Root CA"))
        devices.caFile = { URL(fileURLWithPath: "/tmp/ca.pem") }
        await devices.installCertificate(on: "U1")
        #expect(devices.installs["U1"] == .failed("simctl lỗi"))
        await devices.refresh()
        #expect(devices.proxyAddress == nil)
    }

    @Test func workspaceAttachUsesRunningPortAndCertificate() {
        let workspace = WorkspaceModel()
        let devices = model(log: InstallLog())
        workspace.attach(devices)
        #expect(devices.proxyPort() == nil)
        workspace.proxyState = .running(host: "127.0.0.1", port: 9192)
        workspace.certificate = CertificateInfo(fileURL: URL(fileURLWithPath: "/tmp/x.pem"), error: nil)
        #expect(devices.proxyPort() == 9192)
        #expect(devices.caFile()?.path == "/tmp/x.pem")
        #expect(QRCode.image(for: DevicesModel.certificateURL) != nil)
    }
}
