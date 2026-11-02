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

public struct DeviceActions: Sendable {
    public var listSimulators: @Sendable () async throws -> [SimulatorInfo]
    public var installCertificate: @Sendable (_ udid: String, _ caFile: URL) async throws -> Void
    public var lanAddress: @Sendable () -> String?

    public init(
        listSimulators: @escaping @Sendable () async throws -> [SimulatorInfo],
        installCertificate: @escaping @Sendable (String, URL) async throws -> Void,
        lanAddress: @escaping @Sendable () -> String?
    ) {
        self.listSimulators = listSimulators
        self.installCertificate = installCertificate
        self.lanAddress = lanAddress
    }
}

@Observable
@MainActor
public final class DevicesModel {
    public static let certificatePath = "/pw-cert"

    public var tab = DeviceTab.simulator
    public private(set) var simulators: [SimulatorInfo] = []
    public private(set) var isLoading = false
    public private(set) var listError: String?
    public private(set) var installs: [String: CertInstallState] = [:]
    public private(set) var lanAddress: String?
    @ObservationIgnored public var caFile: () -> URL? = { nil }
    @ObservationIgnored public var proxyPort: () -> Int? = { nil }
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
        isLoading = false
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

    public var certificateURL: String? {
        guard let lanAddress, let port = proxyPort() else { return nil }
        return "http://" + lanAddress + ":" + String(port) + Self.certificatePath
    }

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
