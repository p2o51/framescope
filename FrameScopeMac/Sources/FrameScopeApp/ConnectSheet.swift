//! "Connect a device" — the USB walkthrough, Android 11+ QR pairing, and
//! manual wireless pair/connect. Port of the modal in `index.html` and the
//! `setupConnectModal()` wiring in `src/main.ts`.

import FrameKit
import SwiftUI

struct ConnectSheet: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss

    enum Tab: String, CaseIterable, Identifiable {
        case usb, qr, wifi
        var id: String { rawValue }
        var title: String {
            switch self {
            case .usb: "USB cable"
            case .qr: "QR code"
            case .wifi: "Manual pair"
            }
        }
    }

    @State private var tab: Tab = .usb

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Connect a device")
                    .font(FS.sans(15, .semibold))
                    .foregroundStyle(FS.text)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(FS.muted)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .overlay(alignment: .bottom) {
                Rectangle().fill(FS.border).frame(height: 1)
            }

            HStack(spacing: 6) {
                ForEach(Tab.allCases) { t in
                    Button { tab = t } label: {
                        Text(t.title)
                            .font(FS.sans(13))
                            .foregroundStyle(tab == t ? FS.text : FS.muted)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 7)
                            .overlay(alignment: .bottom) {
                                Rectangle()
                                    .fill(tab == t ? FS.accent : .clear)
                                    .frame(height: 2)
                            }
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)

            Group {
                switch tab {
                case .usb: usbPanel
                case .qr: QRPanel(model: model)
                case .wifi: WifiPanel(model: model)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 468)
        .background(FS.bgElev)
    }

    // MARK: - USB

    private var usbPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                step(1, "On the phone, open **Settings → About phone** and tap **Build number** seven times to unlock Developer options.")
                step(2, "Open **Settings → System → Developer options** and turn on **USB debugging**.")
                step(3, "Plug the phone into this computer with a USB cable. On the phone, tap **Allow** when it asks to trust this computer (tick “Always allow”).")
                step(4, "Click **Refresh** — the device should appear in the picker above.")
            }
            SmallCTA(title: "Refresh devices") {
                Task {
                    await model.refreshDevices()
                    model.show("Device list refreshed")
                }
            }
        }
    }

    private func step(_ n: Int, _ markdown: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(n).")
                .font(FS.mono(12))
                .foregroundStyle(FS.faint)
            Text(.init(markdown))
                .font(FS.sans(13))
                .foregroundStyle(FS.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - QR pairing

private struct QRPanel: View {
    let model: AppModel

    @State private var info: QrPairInfo?
    @State private var status = "Generating code…"
    @State private var statusKind: StatusKind = .neutral
    @State private var showRegen = false
    @State private var pollTask: Task<Void, Never>?

    enum StatusKind { case neutral, ok, err }

    var body: some View {
        VStack(spacing: 12) {
            Text(.init("Android 11+ · On the phone open **Developer options → Wireless debugging → Pair device with QR code**, then point the camera at this code. Same Wi-Fi as this computer."))
                .font(FS.sans(12.5))
                .foregroundStyle(FS.muted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.white)
                    .frame(width: 208, height: 208)
                if let info, let cg = QR.image(for: info.payload) {
                    Image(decorative: cg, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 184, height: 184)
                }
            }

            Text(status)
                .font(FS.mono(12.5))
                .foregroundStyle(statusColor)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if showRegen {
                SmallCTA(title: "New code", ghost: true) { restart() }
            }
        }
        .frame(maxWidth: .infinity)
        .onAppear { restart() }
        .onDisappear { pollTask?.cancel() }
    }

    private var statusColor: Color {
        switch statusKind {
        case .neutral: FS.muted
        case .ok: FS.good
        case .err: FS.bad
        }
    }

    private func restart() {
        pollTask?.cancel()
        showRegen = false
        statusKind = .neutral
        status = "Generating code…"
        let generated = QR.generate()
        info = generated
        status = "Waiting for the phone to scan…"

        pollTask = Task {
            let deadline = Date().addingTimeInterval(90)
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1600))
                if Task.isCancelled { return }
                if Date() > deadline {
                    status = "Code expired."
                    statusKind = .neutral
                    showRegen = true
                    return
                }
                let st = await model.qrPoll(service: generated.service,
                                            password: generated.password)
                if Task.isCancelled { return }
                switch st.state {
                case .waiting:
                    continue
                case .connected, .paired:
                    status = st.message
                    statusKind = .ok
                    await model.refreshDevices()
                    model.show("Device paired")
                    return
                case .error:
                    status = st.message
                    statusKind = .err
                    showRegen = true
                    return
                }
            }
        }
    }
}

// MARK: - manual pair / connect

private struct WifiPanel: View {
    let model: AppModel

    @State private var pairHost = ""
    @State private var pairCode = ""
    @State private var connHost = ""
    @State private var result: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(.init("Android 11+ · Put the phone on the **same Wi-Fi** as this computer, then open **Developer options → Wireless debugging** and turn it on."))
                .font(FS.sans(12.5))
                .foregroundStyle(FS.muted)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                stepTitle(1, "Pair")
                Text(.init("Tap **Pair device with pairing code**. Type the **IP:port** and the 6-digit code it shows."))
                    .font(FS.sans(12.5))
                    .foregroundStyle(FS.muted)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    field("192.168.1.20:37123", $pairHost)
                    field("123456", $pairCode).frame(width: 92)
                    SmallCTA(title: "Pair") {
                        guard !pairHost.trimmed.isEmpty, !pairCode.trimmed.isEmpty else {
                            model.show("Enter the pairing IP:port and code", .error)
                            return
                        }
                        run { await model.pair(hostPort: pairHost, code: pairCode) }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                stepTitle(2, "Connect")
                Text(.init("Use the **IP:port** from the main **Wireless debugging** screen (its port differs from the pairing port)."))
                    .font(FS.sans(12.5))
                    .foregroundStyle(FS.muted)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    field("192.168.1.20:39555", $connHost)
                    SmallCTA(title: "Connect") {
                        guard !connHost.trimmed.isEmpty else {
                            model.show("Enter the device IP:port", .error)
                            return
                        }
                        run { await model.connect(hostPort: connHost) }
                    }
                }
            }

            if let result {
                ScrollView {
                    Text(result)
                        .font(FS.mono(11.5))
                        .foregroundStyle(FS.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 110)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .fsCard(FS.surface, radius: FS.radiusSm)
            }
        }
        .disabled(busy)
    }

    private func run(_ work: @escaping () async -> String) {
        busy = true
        Task {
            result = await work()
            busy = false
        }
    }

    private func stepTitle(_ n: Int, _ title: String) -> some View {
        HStack(spacing: 8) {
            Text("\(n)")
                .font(FS.mono(11))
                .foregroundStyle(FS.accent)
                .frame(width: 20, height: 20)
                .background(Circle().fill(FS.surface))
                .overlay(Circle().strokeBorder(FS.border2, lineWidth: 1))
            Text(title)
                .font(FS.sans(13, .medium))
                .foregroundStyle(FS.text)
        }
    }

    private func field(_ placeholder: String, _ binding: Binding<String>) -> some View {
        TextField("", text: binding, prompt: Text(placeholder).foregroundStyle(FS.faint))
            .textFieldStyle(.plain)
            .font(FS.mono(13))
            .foregroundStyle(FS.text)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .fsCard(FS.surface, radius: FS.radiusSm)
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
