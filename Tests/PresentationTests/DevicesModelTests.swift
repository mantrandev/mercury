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

final class AndroidLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(String, Int?)] = []
    func add(_ serial: String, _ port: Int?) { lock.withLock { entries.append((serial, port)) } }
    var all: [(String, Int?)] { lock.withLock { entries } }
}

@MainActor
struct AndroidDevicesTests {
    @Test func listsAndSetsProxyThroughActions() async {
        let log = AndroidLog()
        let devices = DevicesModel(actions: DeviceActions(
            listSimulators: { [] },
            installCertificate: { _, _ in },
            lanAddress: { nil },
            listAndroid: { [AndroidDeviceInfo(serial: "emulator-5554", state: "device", isEmulator: true)] },
            setAndroidProxy: { serial, port in log.add(serial, port) }
        ))
        #expect(devices.adbAvailable)
        await devices.setAndroidProxy("emulator-5554", enabled: true)
        #expect(devices.androidProxy["emulator-5554"] == .failed("Proxy chưa chạy"))
        devices.proxyPort = { 9091 }
        devices.caFile = { URL(fileURLWithPath: "/Users/me/Library/Application Support/proxy_woman/ca.pem") }
        await devices.refresh()
        #expect(devices.androidDevices.map(\.serial) == ["emulator-5554"])
        await devices.setAndroidProxy("emulator-5554", enabled: true)
        #expect(devices.androidProxy["emulator-5554"] == .set(9091))
        await devices.setAndroidProxy("emulator-5554", enabled: false)
        #expect(devices.androidProxy["emulator-5554"] == .cleared)
        #expect(log.all.map(\.0) == ["emulator-5554", "emulator-5554"])
        #expect(log.all.map(\.1) == [9091, nil])
        #expect(devices.androidPushCommand == "adb push '/Users/me/Library/Application Support/proxy_woman/ca.pem' /sdcard/Download/proxy_woman-ca.pem")
    }

    @Test func missingAdbIsReported() async {
        let devices = DevicesModel(actions: DeviceActions(listSimulators: { [] }, installCertificate: { _, _ in }, lanAddress: { nil }))
        #expect(!devices.adbAvailable)
        await devices.refresh()
        #expect(devices.androidDevices.isEmpty)
    }
}
