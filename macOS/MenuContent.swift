import AppKit
import ClickboardKit
import ClickboardServer
import CommunicateUI
import CoreImage.CIFilterBuiltins
import ServiceManagement
import SwiftUI

/// The panel that opens from the menu bar icon.
struct MenuContent: View {
    /// Why the key that identifies this Mac couldn't be read, if it couldn't.
    var keychainProblem: String?

    @Environment(MacHostController.self) private var host
    @Environment(RemoteServer.self) private var server
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginItemError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(server.name)
                    .font(.headline)
                Text(statusText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if !host.canControlInput {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Clickboard needs your permission to move the pointer and type. If it isn’t in the list that opens, click + to add it.", systemImage: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Allow Access…") { host.requestInputAccess() }
                }
            }

            if host.needsScreenAccess {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Clickboard needs your permission to show this Mac’s screen on your other device. macOS may ask you to quit Clickboard and open it again afterwards.", systemImage: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Allow Screen Recording…") { host.requestScreenAccess() }
                }
            }

            ForEach(server.screenViewers) { viewer in
                Label(
                    viewer.hasSound ? "\(viewer.name) can see this Mac’s screen and hear its sound." : "\(viewer.name) can see this Mac’s screen.",
                    systemImage: viewer.hasSound ? "speaker.wave.2" : "display"
                )
                .fixedSize(horizontal: false, vertical: true)
            }

            if !server.clients.isEmpty || !server.outgoingFiles.isEmpty {
                Divider()
                FilesSection()
            }

            if let keychainProblem {
                Label("iPhones and iPads have to pair again, because Clickboard couldn’t read the key that identifies this Mac. Quit Clickboard and open it again to retry. \(keychainProblem)", systemImage: "key.slash")
                    .fixedSize(horizontal: false, vertical: true)
            }

            ForEach(server.pairing.requests) { request in
                PairingCodeView(host: server.pairing, request: request)
                    .frame(maxWidth: .infinity)
            }

            if !server.pairing.trustedDevices.all.isEmpty {
                Divider()
                PairedDevices()
            }

            if let address = LocalAddress.current, let port = server.listeningPort {
                Divider()
                ConnectionDetails(name: server.name, address: address, port: port)
            }

            Divider()
            Toggle("Open at Login", isOn: $opensAtLogin)
                .onChange(of: opensAtLogin) { _, isOn in setOpensAtLogin(isOn) }
            if let loginItemError {
                Text(loginItemError)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                if !server.isRunning {
                    Button("Try Again") { server.start() }
                }
                Spacer()
                Button("Quit Clickboard") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(16)
        .frame(width: 320)
    }

    private var statusText: String {
        let connected = server.clients.map(\.name)
        if !connected.isEmpty {
            return "Controlled by \(connected.formatted(.list(type: .and)))"
        }
        return switch server.listenerState {
        case .ready: "Ready for your iPhone or iPad"
        case .waiting: "Waiting for a network connection"
        case .failed(let error): "Couldn’t start: \(error.localizedDescription)"
        case .setup, nil: server.isRunning ? "Starting…" : "Not running"
        case .cancelled: "Not running"
        }
    }

    private func setOpensAtLogin(_ isOn: Bool) {
        guard isOn != (SMAppService.mainApp.status == .enabled) else { return }
        do {
            if isOn {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginItemError = nil
        } catch {
            loginItemError = error.localizedDescription
            opensAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

/// The iPhones that can connect without a code, with a button to forget each one.
private struct PairedDevices: View {
    @Environment(RemoteServer.self) private var server

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Paired Devices")
                .font(.subheadline.weight(.semibold))
            ForEach(server.pairing.trustedDevices.all) { device in
                let client = server.clients.first { $0.deviceID == device.id }
                HStack {
                    Label {
                        VStack(alignment: .leading) {
                            Text(device.name)
                            Group {
                                if let details = client?.details {
                                    Text("\(details.model), \(details.system)")
                                    if let battery = details.battery { Text("Battery \(battery.summary)") }
                                } else {
                                    Text("Last connected \((device.lastConnectedAt ?? device.pairedAt).formatted(.relative(presentation: .named)))")
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: client?.details?.model.hasPrefix("iPad") == true ? "ipad" : "iphone")
                    }
                    Spacer()
                    Button("Forget") { server.forget(device) }
                        .controlSize(.small)
                }
            }
        }
    }
}

/// The address and QR code for connecting when Bonjour can't find this Mac.
private struct ConnectionDetails: View {
    let name: String
    let address: String
    let port: UInt16

    var body: some View {
        DisclosureGroup("Connect by Address") {
            VStack(spacing: 8) {
                if let code = qrCode {
                    Image(nsImage: code)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 160, height: 160)
                        .padding(8)
                        .background(.white, in: .rect(cornerRadius: 8))
                        .accessibilityLabel("QR code for connecting to this Mac")
                }
                Text("Scan with the Camera app on your iPhone or iPad, or enter this address and port in Clickboard:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(address)  port \(String(port))")
                    .monospacedDigit()
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 8)
        }
    }

    private var qrCode: NSImage? {
        var components = URLComponents()
        components.scheme = Clickboard.urlScheme
        components.host = "connect"
        components.queryItems = [
            URLQueryItem(name: "host", value: address),
            URLQueryItem(name: "port", value: String(port)),
            URLQueryItem(name: "name", value: name),
        ]
        guard let url = components.url else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        // One pixel per square would be blurred when the view enlarges it.
        guard let output = filter.outputImage?.samplingNearest().transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let representation = NSCIImageRep(ciImage: output)
        let image = NSImage(size: representation.size)
        image.addRepresentation(representation)
        return image
    }
}

/// This Mac's address on the local network.
enum LocalAddress {
    /// The IPv4 address of the first active Wi-Fi or Ethernet interface.
    static var current: String? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return nil }
        defer { freeifaddrs(first) }
        for interface in sequence(first: first, next: { $0?.pointee.ifa_next }) {
            guard let interface = interface?.pointee, let address = interface.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET),
                  Int32(interface.ifa_flags) & (IFF_UP | IFF_RUNNING) == (IFF_UP | IFF_RUNNING),
                  String(cString: interface.ifa_name).hasPrefix("en")
            else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        return nil
    }
}
