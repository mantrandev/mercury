import Foundation
import Observation

public struct SimulatorInfo: Identifiable, Equatable, Sendable {
    public var id: String { udid }
    public var udid: String
    public var name: String
    public var runtime: String

    public init(udid: String, name: String, runtime: String) {
        self.udid = udid
        self.name = name
        self.runtime = runtime
    }
}

public enum CertInstallState: Equatable, Sendable {
    case installing
    case installed
    case failed(String)
}

public enum DeviceTab: String, CaseIterable, Identifiable, Sendable {
    case simulator
    case iOS
    case android

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .simulator: "iOS Simulator"
        case .iOS: "iPhone / iPad"
        case .android: "Android"
        }
    }
}

public struct AndroidDeviceInfo: Identifiable, Equatable, Sendable {
    public var id: String { serial }
    public var serial: String
    public var state: String
    public var isEmulator: Bool

    public init(serial: String, state: String, isEmulator: Bool) {
        self.serial = serial
        self.state = state
        self.isEmulator = isEmulator
    }
}

public enum AndroidProxyState: Equatable, Sendable {
    case applying
    case set(Int)
    case cleared
    case failed(String)
}

public struct DeviceActions: Sendable {
    public var listSimulators: @Sendable () async throws -> [SimulatorInfo]
    public var installCertificate: @Sendable (_ udid: String, _ caFile: URL) async throws -> Void
    public var lanAddress: @Sendable () -> String?
    public var listAndroid: (@Sendable () async throws -> [AndroidDeviceInfo])?
    public var setAndroidProxy: (@Sendable (_ serial: String, _ port: Int?) async throws -> Void)?

    public init(
        listSimulators: @escaping @Sendable () async throws -> [SimulatorInfo],
        installCertificate: @escaping @Sendable (String, URL) async throws -> Void,
        lanAddress: @escaping @Sendable () -> String?,
        listAndroid: (@Sendable () async throws -> [AndroidDeviceInfo])? = nil,
        setAndroidProxy: (@Sendable (String, Int?) async throws -> Void)? = nil
    ) {
        self.listSimulators = listSimulators
        self.installCertificate = installCertificate
        self.lanAddress = lanAddress
        self.listAndroid = listAndroid
        self.setAndroidProxy = setAndroidProxy
    }
}

@Observable
@MainActor
public final class DevicesModel {
    public static let certificateURL = "http://mercury.cert/"

    public var tab = DeviceTab.simulator
    public private(set) var simulators: [SimulatorInfo] = []
    public private(set) var isLoading = false
    public private(set) var listError: String?
    public private(set) var installs: [String: CertInstallState] = [:]
    public private(set) var lanAddress: String?
    public private(set) var androidDevices: [AndroidDeviceInfo] = []
    public private(set) var androidError: String?
    public private(set) var androidProxy: [String: AndroidProxyState] = [:]
    @ObservationIgnored public var caFile: () -> URL? = { nil }
    @ObservationIgnored public var proxyPort: () -> Int? = { nil }
    public var remoteAccess: RemoteAccessModel?
    @ObservationIgnored public var openWindow: (() -> Void)?
    @ObservationIgnored private let actions: DeviceActions

    public init(actions: DeviceActions) {
        self.actions = actions
    }

    public func open(_ tab: DeviceTab) {
        self.tab = tab
        openWindow?()
    }

    public func refresh() async {
        isLoading = true
        lanAddress = actions.lanAddress()
        do {
            simulators = try await actions.listSimulators()
            listError = nil
        } catch {
            simulators = []
            listError = "Không đọc được danh sách simulator: " + error.localizedDescription
        }
        await refreshAndroid()
        isLoading = false
    }

    public var adbAvailable: Bool { actions.listAndroid != nil }

    public func refreshAndroid() async {
        guard let listAndroid = actions.listAndroid else { return }
        do {
            androidDevices = try await listAndroid()
            androidError = nil
        } catch {
            androidDevices = []
            androidError = "Không chạy được adb devices: " + error.localizedDescription
        }
    }

    public func setAndroidProxy(_ serial: String, enabled: Bool) async {
        guard let setAndroidProxy = actions.setAndroidProxy else { return }
        let port = enabled ? proxyPort() : nil
        if enabled && port == nil {
            androidProxy[serial] = .failed("Proxy chưa chạy")
            return
        }
        androidProxy[serial] = .applying
        do {
            try await setAndroidProxy(serial, port)
            androidProxy[serial] = port.map(AndroidProxyState.set) ?? .cleared
        } catch {
            androidProxy[serial] = .failed(error.localizedDescription)
        }
    }

    public var androidPushCommand: String {
        "adb push " + CurlBuilder.quote(caFile()?.path ?? "ca.pem") + " /sdcard/Download/mercury-ca.pem"
    }

    public func installCertificate(on udid: String) async {
        guard let file = caFile() else {
            installs[udid] = .failed("Chưa có Root CA")
            return
        }
        installs[udid] = .installing
        do {
            try await actions.installCertificate(udid, file)
            installs[udid] = .installed
        } catch {
            installs[udid] = .failed(error.localizedDescription)
        }
    }

    public var certificateURL: String { Self.certificateURL }

    public var proxyAddress: String? {
        guard let lanAddress, let port = proxyPort() else { return nil }
        return lanAddress + ":" + String(port)
    }
}

extension WorkspaceModel {
    public func attach(_ devices: DevicesModel) {
        self.devices = devices
        devices.caFile = { [weak self] in self?.certificate?.fileURL }
        devices.proxyPort = { [weak self] in
            guard let self, case .running(_, let port) = self.proxyState else { return nil }
            return port
        }
    }
}
