//! All the UI state and wiring the web build kept in `src/main.ts`.

import FrameKit
import Foundation
import Observation
import SwiftUI

/// One charted window. `nil` values are gaps, exactly as in the uPlot series.
struct ChartPoint: Identifiable, Equatable {
    let id: Int
    let t: Double
    var avg: Double?
    var p90: Double?
    var p99: Double?
    var cpu: Double?
    var gpu: Double?
    var temp: Double?
}

struct ToastMessage: Equatable {
    enum Kind { case info, error }
    var text: String
    var kind: Kind = .info
    var id = UUID()
}

@MainActor
@Observable
final class AppModel {

    // ---- configuration ----
    var devices: [DeviceInfo] = []
    var selectedSerial = "" { didSet { if oldValue != selectedSerial { onDeviceChange() } } }
    var packages: [PackageInfo] = []
    var selectedPackage = ""
    var layerMode: LayerMode = .auto
    var intervalMs: UInt64 = 1000
    var toggles = MetricToggles()

    // ---- live view ----
    var capturing = false
    var captureHint = "Select a device and app to begin."
    var layerLine = "Idle — no layer selected."
    var points: [ChartPoint] = []
    var histogram: [HistBucket] = []
    var lastSample: Sample?
    private var fpsSeries: [Double] = []

    // ---- sessions ----
    var sessions: [SessionMeta] = []

    // ---- chrome ----
    var toast: ToastMessage?
    var showConnect = false
    var adbMissing = !ADB.isAvailable

    private let store: SessionStore
    private let controller: CaptureController

    init(store: SessionStore = .shared) {
        self.store = store
        self.controller = CaptureController(store: store)
    }

    var ready: Bool { !selectedSerial.isEmpty && !selectedPackage.isEmpty }
    var canToggleCapture: Bool { capturing || ready }
    var configLocked: Bool { capturing }

    /// Population std-dev of the per-window average FPS — the Var(FPS) tile.
    var fpsStdDev: Double? {
        guard fpsSeries.count >= 2 else { return nil }
        let mean = fpsSeries.reduce(0, +) / Double(fpsSeries.count)
        let varsum = fpsSeries.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
        return (varsum / Double(fpsSeries.count)).squareRoot()
    }

    // MARK: - startup

    func start() {
        Task {
            await refreshDevices()
            await loadSessions()
        }
    }

    // MARK: - devices & packages

    func refreshDevices() async {
        do {
            let devices = try await bg { try ADB.listDevices() }
            let prev = selectedSerial
            self.devices = devices
            adbMissing = !ADB.isAvailable
            if devices.contains(where: { $0.serial == prev }) {
                // keep the current selection
            } else {
                selectedSerial = devices.first?.serial ?? ""
                if selectedSerial.isEmpty { onDeviceChange() }
            }
        } catch {
            show("adb error: \(error.localizedDescription)", .error)
        }
    }

    private func onDeviceChange() {
        packages = []
        selectedPackage = ""
        guard !selectedSerial.isEmpty else {
            updateHint()
            return
        }
        let serial = selectedSerial
        Task {
            do {
                let pkgs = try await bg { try ADB.listPackages(serial) }
                guard serial == selectedSerial else { return }
                packages = pkgs
                if let fg = pkgs.first(where: \.foreground) {
                    selectedPackage = fg.package
                }
            } catch {
                show("Could not list packages: \(error.localizedDescription)", .error)
            }
            updateHint()
        }
    }

    func detectForeground() {
        let serial = selectedSerial
        guard !serial.isEmpty else { return }
        Task {
            let pkg = await bgOptional { ADB.foregroundPackage(serial) }
            guard let pkg else {
                show("No foreground app detected", .error)
                return
            }
            if !packages.contains(where: { $0.package == pkg }) {
                packages.insert(PackageInfo(package: pkg, foreground: true), at: 0)
            }
            selectedPackage = pkg
            updateHint()
            show("Foreground app: \(pkg)")
        }
    }

    func updateHint() {
        guard !capturing else { return }
        captureHint = ready ? "Ready to capture." : "Select a device and app to begin."
    }

    // MARK: - capture

    func toggleCapture() {
        capturing ? stopCapture() : startCapture()
    }

    private func startCapture() {
        let config = StartConfig(serial: selectedSerial,
                                 package: selectedPackage,
                                 layerMode: layerMode,
                                 intervalMs: intervalMs,
                                 metrics: toggles)
        resetLive()
        do {
            try controller.start(config: config) { [weak self] event in
                Task { @MainActor in self?.handle(event) }
            }
            capturing = true
            captureHint = "Capturing… frames stream live below."
        } catch {
            show("Failed to start: \(error.localizedDescription)", .error)
        }
    }

    private func stopCapture() {
        controller.stop()
        captureHint = "Stopping…"
    }

    private func handle(_ event: SamplerEvent) {
        switch event {
        case .sample(let s):
            onSample(s)
        case .error(let message):
            show("Capture error: \(message)", .error)
            finishCapture()
        case .ended:
            show("Session saved.")
            finishCapture()
        }
    }

    private func finishCapture() {
        capturing = false
        updateHint()
        Task { await loadSessions() }
    }

    private func resetLive() {
        points = []
        histogram = []
        fpsSeries = []
        lastSample = nil
        layerLine = "Idle — no layer selected."
    }

    private func onSample(_ s: Sample) {
        var p = ChartPoint(id: points.count, t: Double(s.tMs) / 1000.0)
        if let f = s.frame {
            p.avg = f.avgFps
            p.p90 = f.fpsP90
            p.p99 = f.fpsP99
            histogram = f.histogram
            fpsSeries.append(f.avgFps)
            layerLine = s.layerName.map { "Layer: \($0)" }
                ?? "No matching surface layer in this window."
        } else {
            layerLine = "No frames for the selected app in this window."
        }
        p.cpu = s.cpuPct
        p.gpu = s.gpuPct
        p.temp = s.tempC
        points.append(p)
        lastSample = s
    }

    // MARK: - sessions

    func loadSessions() async {
        do {
            sessions = try await bg { [store] in try store.listSessions() }
        } catch {
            show(error.localizedDescription, .error)
        }
    }

    func view(session: SessionMeta) {
        if capturing {
            show("Stop capture first.", .error)
            return
        }
        Task {
            do {
                let samples = try await bg { [store] in try store.samples(sessionID: session.id) }
                resetLive()
                var pts: [ChartPoint] = []
                pts.reserveCapacity(samples.count)
                var lastHist: [HistBucket] = []
                var lastWithFrame: Sample?
                for (i, sm) in samples.enumerated() {
                    var p = ChartPoint(id: i, t: Double(sm.tMs) / 1000.0)
                    p.avg = sm.frame?.avgFps
                    p.p90 = sm.frame?.fpsP90
                    p.p99 = sm.frame?.fpsP99
                    p.cpu = sm.cpuPct
                    p.gpu = sm.gpuPct
                    p.temp = sm.tempC
                    pts.append(p)
                    if let h = sm.frame?.histogram, !h.isEmpty { lastHist = h }
                    if sm.frame != nil { lastWithFrame = sm }
                }
                points = pts
                histogram = lastHist
                fpsSeries = samples.compactMap { $0.frame?.avgFps }
                lastSample = lastWithFrame ?? samples.last
                layerLine = "Reviewing session #\(session.id) — \(session.package)"
                show("Loaded session #\(session.id)")
            } catch {
                show(error.localizedDescription, .error)
            }
        }
    }

    func exportCSV(session: SessionMeta) {
        guard let url = savePanel(name: "framescope-session-\(session.id).csv",
                                  type: "csv") else { return }
        Task {
            do {
                try await bg { [store] in try store.exportCSV(sessionID: session.id, to: url.path) }
                show("Exported to \(url.path)")
            } catch {
                show("Export failed: \(error.localizedDescription)", .error)
            }
        }
    }

    func exportReport(session: SessionMeta) {
        Task {
            do {
                let samples = try await bg { [store] in try store.samples(sessionID: session.id) }
                guard !samples.isEmpty else {
                    show("Session has no samples.", .error)
                    return
                }
                guard let url = savePanel(name: "framescope-report-\(session.id).html",
                                          type: "html") else { return }
                let html = await bgValue { Report.build(meta: session, samples: samples) }
                try html.write(to: url, atomically: true, encoding: .utf8)
                show("Report saved to \(url.path)")
            } catch {
                show("Report failed: \(error.localizedDescription)", .error)
            }
        }
    }

    func delete(session: SessionMeta) {
        Task {
            do {
                try await bg { [store] in try store.deleteSession(session.id) }
                await loadSessions()
            } catch {
                show(error.localizedDescription, .error)
            }
        }
    }

    // MARK: - connect

    func pair(hostPort: String, code: String) async -> String {
        do {
            let out = try await bg { try ADB.pair(hostPort, code) }
            await refreshDevices()
            return out
        } catch {
            return error.localizedDescription
        }
    }

    func connect(hostPort: String) async -> String {
        do {
            let out = try await bg { try ADB.connect(hostPort) }
            await refreshDevices()
            return out
        } catch {
            return error.localizedDescription
        }
    }

    func qrPoll(service: String, password: String) async -> QrPairStatus {
        await bgValue { ADB.qrPairPoll(service: service, password: password) }
    }

    // MARK: - chrome

    func show(_ text: String, _ kind: ToastMessage.Kind = .info) {
        toast = ToastMessage(text: text, kind: kind)
        let id = toast?.id
        Task {
            try? await Task.sleep(for: .seconds(3.2))
            if toast?.id == id { toast = nil }
        }
    }

    private func savePanel(name: String, type: String) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [type == "csv" ? .commaSeparatedText : .html]
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }
}

// MARK: - off-main-actor helpers

/// Run blocking adb/SQLite work off the main actor.
func bg<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { cont in
        DispatchQueue.global(qos: .userInitiated).async {
            cont.resume(with: Result { try work() })
        }
    }
}

func bgValue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { cont in
        DispatchQueue.global(qos: .userInitiated).async { cont.resume(returning: work()) }
    }
}

func bgOptional<T: Sendable>(_ work: @escaping @Sendable () -> T?) async -> T? {
    await withCheckedContinuation { cont in
        DispatchQueue.global(qos: .userInitiated).async { cont.resume(returning: work()) }
    }
}
