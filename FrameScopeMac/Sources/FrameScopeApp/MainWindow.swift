//! The window: top bar + the three-column layout + the toast overlay.

import FrameKit
import SwiftUI

struct MainWindow: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            TopBar(model: model)
            HStack(alignment: .top, spacing: 16) {
                ConfigPanel(model: model)
                LiveView(model: model)
                    .frame(maxWidth: .infinity)
                SessionsPanel(model: model)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            .frame(maxHeight: .infinity)
        }
        .background(background)
        .overlay(alignment: .bottom) {
            if let toast = model.toast { ToastView(toast: toast) }
        }
        .animation(.easeOut(duration: 0.2), value: model.toast)
        .sheet(isPresented: $model.showConnect) {
            ConnectSheet(model: model)
        }
        .preferredColorScheme(.dark)
    }

    /// The body's radial wash over the flat background.
    private var background: some View {
        ZStack {
            FS.bg
            RadialGradient(colors: [Color(hex: 0x787ABE).opacity(0.10), .clear],
                           center: UnitPoint(x: 0.72, y: -0.12),
                           startRadius: 0, endRadius: 620)
        }
        .ignoresSafeArea()
    }
}

// MARK: - top bar

struct TopBar: View {
    @Bindable var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 11) {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(FS.accent)
                    .frame(width: 34, height: 34)
                    .fsCard(FS.surface, radius: 9, border: FS.border2)
                VStack(alignment: .leading, spacing: 1) {
                    Text("FrameScope")
                        .font(FS.sans(15, .semibold))
                        .foregroundStyle(FS.text)
                    Text("SurfaceFlinger timestats profiler")
                        .font(FS.sans(11))
                        .foregroundStyle(FS.faint)
                }
            }

            Spacer(minLength: 12)

            FSSelect(options: deviceOptions,
                     selection: $model.selectedSerial,
                     systemImage: "iphone",
                     isEnabled: !model.configLocked) { serial in
                Text(deviceLabel(serial))
            }
            .frame(width: 248)

            ChipButton(title: "Connect") { model.showConnect = true }
                .help("Connect a device over USB or wireless debugging")

            IconButton(systemImage: "arrow.clockwise", help: "Refresh device list") {
                Task { await model.refreshDevices() }
            }
            .disabled(model.configLocked)

            HStack(spacing: 7) {
                Circle()
                    .fill(model.selectedSerial.isEmpty ? FS.faint : FS.good)
                    .frame(width: 7, height: 7)
                Text("Device")
                    .font(FS.sans(12))
                    .foregroundStyle(FS.muted)
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .fsCard(FS.surface, radius: FS.radiusSm)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 13)
        .background(FS.bgElev)
        .overlay(alignment: .bottom) {
            Rectangle().fill(FS.border).frame(height: 1)
        }
    }

    private var deviceOptions: [String] {
        model.devices.isEmpty ? [""] : model.devices.map(\.serial)
    }

    private func deviceLabel(_ serial: String) -> String {
        guard !serial.isEmpty else {
            return model.adbMissing ? "adb not found" : "No device"
        }
        return model.devices.first { $0.serial == serial }?.label ?? serial
    }
}

// MARK: - toast

struct ToastView: View {
    let toast: ToastMessage

    var body: some View {
        Text(toast.text)
            .font(FS.sans(13))
            .foregroundStyle(FS.text)
            .lineLimit(3)
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .background(FS.bgElev,
                        in: RoundedRectangle(cornerRadius: FS.radiusSm, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: FS.radiusSm, style: .continuous)
                    .strokeBorder(FS.border2, lineWidth: 1)
            )
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(toast.kind == .error ? FS.bad : FS.accent)
                    .frame(width: 2)
                    .clipShape(RoundedRectangle(cornerRadius: 1))
            }
            .frame(maxWidth: 520)
            .padding(.bottom, 20)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
