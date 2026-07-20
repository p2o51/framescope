//! The left column: target app, surface layer, sample interval, the five
//! extended-metric switches, and the capture button.

import FrameKit
import SwiftUI

struct ConfigPanel: View {
    @Bindable var model: AppModel

    private let intervals: [UInt64] = [500, 1000, 2000]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                Text("Session").fsPanelTitle()
                    .padding(.bottom, -1)

                VStack(alignment: .leading, spacing: 7) {
                    FieldLabel(text: "Target app")
                    HStack(spacing: 8) {
                        FSSelect(options: packageOptions,
                                 selection: $model.selectedPackage,
                                 systemImage: "scope",
                                 isEnabled: !model.configLocked) { pkg in
                            Text(packageLabel(pkg))
                        }
                        ChipButton(title: "Foreground") { model.detectForeground() }
                            .disabled(model.configLocked)
                            .help("Use the app currently in the foreground")
                    }
                }

                VStack(alignment: .leading, spacing: 7) {
                    FieldLabel(text: "Surface layer")
                    FSSelect(options: LayerMode.allCases,
                             selection: $model.layerMode,
                             systemImage: "square.3.layers.3d",
                             isEnabled: !model.configLocked) { mode in
                        Text(mode.title)
                    }
                }

                VStack(alignment: .leading, spacing: 7) {
                    FieldLabel(text: "Sample interval")
                    FSSelect(options: intervals,
                             selection: $model.intervalMs,
                             systemImage: "clock",
                             isEnabled: !model.configLocked) { ms in
                        Text(Fmt.interval(ms))
                    }
                }

                VStack(alignment: .leading, spacing: 7) {
                    FieldLabel(text: "Extended metrics")
                    VStack(spacing: 0) {
                        toggleRow("cpu", "CPU", $model.toggles.cpu, last: false)
                        toggleRow("memorychip", "Memory (PSS)", $model.toggles.mem, last: false)
                        toggleRow("thermometer.medium", "Temperature", $model.toggles.temp, last: false)
                        toggleRow("bolt.fill", "Power (mA/V)", $model.toggles.power, last: false)
                        toggleRow("arrow.up.arrow.down", "Network", $model.toggles.net, last: true)
                    }
                }

                VStack(alignment: .leading, spacing: 11) {
                    CTAButton(title: model.capturing ? "Stop capture" : "Start capture",
                              recording: model.capturing) {
                        model.toggleCapture()
                    }
                    .disabled(!model.canToggleCapture)
                    .opacity(model.canToggleCapture ? 1 : 0.4)

                    Text(model.captureHint)
                        .font(FS.sans(12))
                        .foregroundStyle(FS.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 4)
            }
            .padding(18)
        }
        .frame(width: 288)
        .fsCard()
    }

    // MARK: - pieces

    private var packageOptions: [String] {
        var opts = model.packages.map(\.package)
        if !model.selectedPackage.isEmpty && !opts.contains(model.selectedPackage) {
            opts.insert(model.selectedPackage, at: 0)
        }
        if opts.isEmpty { opts = [""] }
        return opts
    }

    private func packageLabel(_ pkg: String) -> String {
        if pkg.isEmpty { return "—" }
        let isForeground = model.packages.first { $0.package == pkg }?.foreground ?? false
        return (isForeground ? "★ " : "") + pkg
    }

    private func toggleRow(_ icon: String, _ label: String,
                           _ binding: Binding<Bool>, last: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundStyle(FS.faint)
                    .frame(width: 18)
                Text(label)
                    .font(FS.sans(13.5))
                    .foregroundStyle(FS.text)
                Spacer(minLength: 6)
                Toggle("", isOn: binding)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(FS.accent)
                    .disabled(model.configLocked)
            }
            .padding(.vertical, 6)
            if !last {
                Rectangle().fill(FS.inset).frame(height: 1)
            }
        }
    }
}
