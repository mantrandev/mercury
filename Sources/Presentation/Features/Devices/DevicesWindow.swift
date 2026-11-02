import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

public struct DevicesWindow: View {
    public static let windowID = "devices"
    @Bindable var devices: DevicesModel
    let systemProxy: SystemProxyModel?

    public init(devices: DevicesModel, systemProxy: SystemProxyModel?) {
        self.devices = devices
        self.systemProxy = systemProxy
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $devices.tab) {
                    ForEach(DeviceTab.allCases) { Text(verbatim: $0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
            }
            .padding(.horizontal, PWSpace.s4)
            .padding(.vertical, PWSpace.s3)
            Divider()
            ScrollView {
                Group {
                    switch devices.tab {
                    case .simulator: SimulatorPane(devices: devices, systemProxy: systemProxy)
                    case .iOS: PhysicalDevicePane(devices: devices, platform: .iOS)
                    case .android:
                        VStack(alignment: .leading, spacing: PWSpace.s6) {
                            AndroidEmulatorPane(devices: devices)
                            Divider()
                            PhysicalDevicePane(devices: devices, platform: .android)
                        }
                    }
                }
                .padding(PWSpace.s4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 680, minHeight: 480)
        .background(PWColor.bgSurface)
        .task { await devices.refresh() }
    }
}

struct DeviceStep: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: PWSpace.s2) {
            Text(verbatim: String(number))
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(PWColor.textOnAccent)
                .frame(width: 18, height: 18)
                .background(Circle().fill(PWColor.accentFill))
            Text(verbatim: text)
                .font(.system(size: 13))
                .foregroundStyle(PWColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SimulatorPane: View {
    let devices: DevicesModel
    let systemProxy: SystemProxyModel?

    var body: some View {
        VStack(alignment: .leading, spacing: PWSpace.s4) {
            VStack(alignment: .leading, spacing: PWSpace.s2) {
                Text("iOS Simulator").font(.system(size: 15, weight: .semibold))
                Text("Simulator dùng proxy của Mac, nên chỉ cần bật system proxy. Sau đó cài Root CA vào từng simulator để xem HTTPS.")
                    .font(.system(size: 12))
                    .foregroundStyle(PWColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let systemProxy {
                HStack(spacing: PWSpace.s2) {
                    Image(systemName: systemProxy.status == .on ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(systemProxy.status == .on ? PWColor.success : PWColor.warning)
                    Text(verbatim: "System proxy: " + SystemProxyText.status(systemProxy.status))
                        .font(.system(size: 12))
                        .foregroundStyle(PWColor.textPrimary)
                    Spacer()
                    SystemProxyMenuItems(systemProxy: systemProxy)
                        .controlSize(.small)
                }
                .padding(PWSpace.s3)
                .background(RoundedRectangle(cornerRadius: PWRadius.card).fill(PWColor.bgSurfaceAlt))
            }
            HStack {
                SectionLabel(text: "Simulator đang chạy")
                Spacer()
                if devices.isLoading { ProgressView().controlSize(.small) }
                Button("Làm mới") { Task { await devices.refresh() } }
                    .controlSize(.small)
            }
            if let error = devices.listError {
                InlineBanner(symbol: "exclamationmark.triangle.fill", text: Text(verbatim: error), foreground: PWColor.warning, background: PWColor.warningTint) { EmptyView() }
            } else if devices.simulators.isEmpty && !devices.isLoading {
                Text("Không có simulator nào đang chạy. Mở Simulator rồi bấm Làm mới.")
                    .font(.system(size: 12))
                    .foregroundStyle(PWColor.textTertiary)
            }
            VStack(spacing: 0) {
                ForEach(devices.simulators) { simulator in
                    SimulatorRow(simulator: simulator, state: devices.installs[simulator.udid]) {
                        Task { await devices.installCertificate(on: simulator.udid) }
                    }
                    if simulator.id != devices.simulators.last?.id { Divider() }
                }
            }
            .background(RoundedRectangle(cornerRadius: PWRadius.card).strokeBorder(PWColor.borderSubtle))
            Text("Nút cài chạy: xcrun simctl keychain <udid> add-root-cert ca.pem. Chỉ ảnh hưởng simulator đó, không đụng Keychain của Mac.")
                .font(.system(size: 11))
                .foregroundStyle(PWColor.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SimulatorRow: View {
    let simulator: SimulatorInfo
    let state: CertInstallState?
    let install: () -> Void

    var body: some View {
        HStack(spacing: PWSpace.s3) {
            Image(systemName: simulator.name.localizedCaseInsensitiveContains("ipad") ? "ipad" : "iphone")
                .font(.system(size: 18))
                .foregroundStyle(PWColor.textSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: simulator.name).font(.system(size: 13, weight: .medium))
                Text(verbatim: simulator.runtime + " · " + simulator.udid)
                    .font(PWFont.capsuleAddress)
                    .foregroundStyle(PWColor.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            switch state {
            case .installing:
                ProgressView().controlSize(.small)
            case .installed:
                Label("Đã cài CA", systemImage: "checkmark.seal.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(PWColor.success)
            case .failed(let message):
                Label("Lỗi", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(PWColor.error)
                    .help(message)
            case nil:
                EmptyView()
            }
            Button(state == .installed ? "Cài lại" : "Cài CA vào Simulator", action: install)
                .disabled(state == .installing)
        }
        .padding(.horizontal, PWSpace.s3)
        .padding(.vertical, PWSpace.s2)
    }
}

struct AndroidEmulatorPane: View {
    let devices: DevicesModel

    static let securityConfig = """
    <network-security-config>
      <debug-overrides>
        <trust-anchors>
          <certificates src="user" />
        </trust-anchors>
      </debug-overrides>
    </network-security-config>
    """

    var body: some View {
        VStack(alignment: .leading, spacing: PWSpace.s4) {
            VStack(alignment: .leading, spacing: PWSpace.s2) {
                Text("Android Emulator").font(.system(size: 15, weight: .semibold))
                Text("Emulator nhìn thấy Mac ở 10.0.2.2. Đặt proxy bằng adb, không cần sửa Wi-Fi trong máy ảo.")
                    .font(.system(size: 12))
                    .foregroundStyle(PWColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !devices.adbAvailable {
                VStack(alignment: .leading, spacing: PWSpace.s2) {
                    Label("Không tìm thấy adb", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(PWColor.warning)
                    Text("Cài Android platform-tools bằng một trong hai cách, rồi mở lại cửa sổ này:")
                        .font(.system(size: 12))
                    CommandLine(text: "brew install --cask android-platform-tools")
                    Text("Hoặc Android Studio → Settings → Languages & Frameworks → Android SDK → SDK Tools → Android SDK Platform-Tools.")
                        .font(.system(size: 12))
                        .foregroundStyle(PWColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(PWSpace.s3)
                .background(RoundedRectangle(cornerRadius: PWRadius.card).fill(PWColor.warningTint))
            } else {
                HStack {
                    SectionLabel(text: "Thiết bị adb")
                    Spacer()
                    Button("Làm mới") { Task { await devices.refreshAndroid() } }
                        .controlSize(.small)
                }
                if let error = devices.androidError {
                    InlineBanner(symbol: "exclamationmark.triangle.fill", text: Text(verbatim: error), foreground: PWColor.warning, background: PWColor.warningTint) { EmptyView() }
                } else if devices.androidDevices.isEmpty {
                    Text("Không có emulator nào đang chạy. Mở emulator rồi bấm Làm mới.")
                        .font(.system(size: 12))
                        .foregroundStyle(PWColor.textTertiary)
                }
                VStack(spacing: 0) {
                    ForEach(devices.androidDevices) { device in
                        AndroidDeviceRow(device: device, state: devices.androidProxy[device.serial]) { enabled in
                            Task { await devices.setAndroidProxy(device.serial, enabled: enabled) }
                        }
                        if device.id != devices.androidDevices.last?.id { Divider() }
                    }
                }
                .background(RoundedRectangle(cornerRadius: PWRadius.card).strokeBorder(PWColor.borderSubtle))
            }
            VStack(alignment: .leading, spacing: PWSpace.s2) {
                SectionLabel(text: "Cài Root CA")
                DeviceStep(number: 1, text: "Đặt proxy cho emulator bằng nút ở trên.")
                DeviceStep(number: 2, text: "Chép CA vào máy ảo:")
                CommandLine(text: devices.androidPushCommand)
                    .padding(.leading, 26)
                DeviceStep(number: 3, text: "Trong emulator: Cài đặt → Bảo mật → Mã hoá và thông tin xác thực → Cài chứng chỉ → Chứng chỉ CA → chọn proxy_woman-ca.pem trong Download.")
                DeviceStep(number: 4, text: "Từ Android 7, app chỉ tin CA người dùng khi khai báo network_security_config. Thêm vào bản debug của app:")
                CommandLine(text: Self.securityConfig)
                    .padding(.leading, 26)
            }
        }
    }
}

struct AndroidDeviceRow: View {
    let device: AndroidDeviceInfo
    let state: AndroidProxyState?
    let setProxy: (Bool) -> Void

    var body: some View {
        HStack(spacing: PWSpace.s3) {
            Image(systemName: device.isEmulator ? "rectangle.portrait.on.rectangle.portrait" : "candybarphone")
                .font(.system(size: 16))
                .foregroundStyle(PWColor.textSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: device.serial).font(.system(size: 13, weight: .medium))
                Text(verbatim: device.isEmulator ? "Emulator · " + device.state : "Thiết bị thật · " + device.state + " · dùng hướng dẫn Wi-Fi bên dưới")
                    .font(.system(size: 11))
                    .foregroundStyle(PWColor.textTertiary)
            }
            Spacer()
            switch state {
            case .applying:
                ProgressView().controlSize(.small)
            case .set(let port):
                Label("Proxy 10.0.2.2:" + String(port), systemImage: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(PWColor.success)
            case .cleared:
                Text("Đã gỡ proxy").font(.system(size: 12)).foregroundStyle(PWColor.textSecondary)
            case .failed(let message):
                Label("Lỗi", systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(PWColor.error).help(message)
            case nil:
                EmptyView()
            }
            Button("Gỡ proxy") { setProxy(false) }
                .disabled(!device.isEmulator || device.state != "device" || state == .applying)
            Button("Đặt proxy cho emulator") { setProxy(true) }
                .disabled(!device.isEmulator || device.state != "device" || state == .applying)
        }
        .padding(.horizontal, PWSpace.s3)
        .padding(.vertical, PWSpace.s2)
    }
}

struct CommandLine: View {
    let text: String

    var body: some View {
        HStack(alignment: .top) {
            Text(verbatim: text)
                .font(PWFont.capsuleAddress)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
            .controlSize(.small)
        }
        .padding(PWSpace.s2)
        .background(RoundedRectangle(cornerRadius: PWRadius.control).fill(PWColor.bgSurfaceAlt))
    }
}

enum DevicePlatform {
    case iOS
    case android
}

struct PhysicalDevicePane: View {
    let devices: DevicesModel
    let platform: DevicePlatform

    private var steps: [String] {
        let address = devices.proxyAddress ?? "<IP Mac>:<cổng>"
        switch platform {
        case .iOS:
            return [
                "Nối iPhone và Mac vào cùng một mạng Wi-Fi.",
                "Cài đặt → Wi-Fi → (i) cạnh mạng đang dùng → Định cấu hình proxy → Thủ công. Máy chủ và cổng: " + address + ".",
                "Mở Safari, quét mã QR hoặc gõ " + DevicesModel.certificateURL + " để tải Root CA. Trang này chỉ mở được khi đã đặt proxy.",
                "Cài đặt → Cài đặt chung → VPN & Quản lý thiết bị → cài hồ sơ proxy_woman.",
                "Cài đặt → Cài đặt chung → Giới thiệu → Cài đặt tin cậy chứng nhận → bật proxy_woman Root CA.",
            ]
        case .android:
            return [
                "Nối điện thoại và Mac vào cùng một mạng Wi-Fi.",
                "Cài đặt → Wi-Fi → giữ tên mạng → Sửa → Tuỳ chọn nâng cao → Proxy: Thủ công. Tên máy chủ và cổng: " + address + ".",
                "Mở Chrome, quét mã QR hoặc gõ " + DevicesModel.certificateURL + " để tải Root CA. Trang này chỉ mở được khi đã đặt proxy.",
                "Cài đặt → Bảo mật → Mã hoá và thông tin xác thực → Cài chứng chỉ → Chứng chỉ CA.",
                "Từ Android 7, app chỉ tin CA người dùng khi network_security_config cho phép. Bản debug của app bạn cần khai báo <certificates src=\"user\"/>.",
            ]
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PWSpace.s4) {
            if let remote = devices.remoteAccess {
                RemoteAccessCard(remote: remote)
            }
            HStack(alignment: .top, spacing: PWSpace.s6) {
                VStack(alignment: .leading, spacing: PWSpace.s3) {
                    Grid(alignment: .leading, horizontalSpacing: PWSpace.s4, verticalSpacing: PWSpace.s2) {
                        GridRow {
                            Text("IP của Mac").foregroundStyle(PWColor.textSecondary)
                            Text(verbatim: devices.lanAddress ?? "Không tìm thấy mạng LAN").font(PWFont.capsuleAddress)
                        }
                        GridRow {
                            Text("Cổng").foregroundStyle(PWColor.textSecondary)
                            Text(verbatim: devices.proxyPort().map(String.init) ?? "-").font(PWFont.capsuleAddress)
                        }
                        GridRow {
                            Text("Tải CA").foregroundStyle(PWColor.textSecondary)
                            HStack {
                                Text(verbatim: devices.certificateURL).font(PWFont.capsuleAddress).textSelection(.enabled)
                                Button("Copy") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(devices.certificateURL, forType: .string)
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                    .font(.system(size: 13))
                    VStack(alignment: .leading, spacing: PWSpace.s2) {
                        ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                            DeviceStep(number: index + 1, text: step)
                        }
                    }
                }
                Spacer(minLength: 0)
                VStack(spacing: PWSpace.s2) {
                    if let image = QRCode.image(for: devices.certificateURL) {
                        Image(nsImage: image)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 168, height: 168)
                            .padding(PWSpace.s2)
                            .background(RoundedRectangle(cornerRadius: PWRadius.card).fill(Color.white))
                        Text("Đặt proxy trước, rồi quét để tải Root CA").font(.system(size: 11)).foregroundStyle(PWColor.textTertiary)
                    }
                }
            }
        }
    }
}

struct RemoteAccessCard: View {
    let remote: RemoteAccessModel
    @State private var newClient = ""
    @State private var invalid = false

    var body: some View {
        VStack(alignment: .leading, spacing: PWSpace.s3) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cho phép thiết bị ngoài").font(.system(size: 13, weight: .semibold))
                    Text(remote.settings.isEnabled ? "Proxy nghe trên mạng LAN. Chỉ IP trong danh sách được dùng." : "Tắt. Proxy chỉ nhận kết nối từ máy này.")
                        .font(.system(size: 11))
                        .foregroundStyle(PWColor.textSecondary)
                }
                Spacer()
                Toggle("Cho phép thiết bị ngoài", isOn: Binding { remote.settings.isEnabled } set: { remote.setEnabled($0) })
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            if remote.settings.isEnabled {
                Toggle("Hỏi khi có thiết bị mới", isOn: Binding { remote.settings.requireApproval } set: { remote.setRequireApproval($0) })
                    .toggleStyle(.checkbox)
                VStack(alignment: .leading, spacing: PWSpace.s1) {
                    SectionLabel(text: "IP hoặc CIDR được phép")
                    ForEach(remote.settings.allowedClients, id: \.self) { entry in
                        HStack {
                            Image(systemName: "iphone").foregroundStyle(PWColor.textTertiary)
                            Text(verbatim: entry).font(PWFont.capsuleAddress)
                            Spacer()
                            Button {
                                remote.removeClient(entry)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(PWColor.textTertiary)
                            .help("Bỏ khỏi danh sách")
                            .accessibilityLabel(Text("Bỏ khỏi danh sách"))
                        }
                    }
                    HStack {
                        TextField("192.168.1.0/24", text: $newClient)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit(add)
                        Button("Thêm", action: add)
                            .disabled(newClient.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if invalid {
                        Text("Nhập IPv4, IPv6 hoặc CIDR như 192.168.1.0/24").font(.system(size: 11)).foregroundStyle(PWColor.warning)
                    }
                }
            }
        }
        .padding(PWSpace.s3)
        .background(RoundedRectangle(cornerRadius: PWRadius.card).fill(remote.settings.isEnabled ? PWColor.bgSurfaceAlt : PWColor.warningTint))
    }

    private func add() {
        invalid = !remote.addClient(newClient)
        if !invalid { newClient = "" }
    }
}

struct RemoteRequestBanner: View {
    let remote: RemoteAccessModel

    var body: some View {
        if let request = remote.pending.first {
            InlineBanner(
                symbol: "iphone.radiowaves.left.and.right",
                text: Text(verbatim: "Thiết bị " + request.ip + " muốn kết nối" + (remote.pending.count > 1 ? " · còn " + String(remote.pending.count - 1) + " thiết bị chờ" : "")),
                foreground: PWColor.info,
                background: PWColor.infoTint
            ) {
                Button("Từ chối") { Task { await remote.deny(request) } }
                Button("Cho phép") { Task { await remote.approve(request) } }
                    .buttonStyle(.borderedProminent)
            }
            Divider()
        }
    }
}

enum QRCode {
    static func image(for text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let representation = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: representation.size)
        image.addRepresentation(representation)
        return image
    }
}
