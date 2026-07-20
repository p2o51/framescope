//! Headless UI snapshots — renders the main views to PNGs with an offscreen
//! `ImageRenderer`, so the layout can be checked without a device attached and
//! without screen-recording permission.
//!
//!   swift run FrameScopeApp --snapshot /tmp/shots

import FrameKit
import SwiftUI
import AppKit

@MainActor
enum Snapshotter {

    static func run(outputDir: String) {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        try? FileManager.default.createDirectory(atPath: outputDir, withIntermediateDirectories: true)

        let idle = demoModel(withData: false)
        let live = demoModel(withData: true)

        snap(MainWindow(model: idle), name: "main-idle",
             size: NSSize(width: 1240, height: 820), in: outputDir)
        snap(MainWindow(model: live), name: "main-capturing",
             size: NSSize(width: 1240, height: 820), in: outputDir)
        snap(ConnectSheet(model: live), name: "connect-usb",
             size: NSSize(width: 468, height: 460), in: outputDir)
        // Tall enough that every chart is above the fold, for design review.
        snap(MainWindow(model: live), name: "main-charts",
             size: NSSize(width: 1240, height: 1500), in: outputDir)

        FileHandle.standardError.write(Data("snapshots written to \(outputDir)\n".utf8))
    }

    /// Hosted in an offscreen `NSWindow` so AppKit-backed controls (menus,
    /// scroll views, Charts) render exactly as they do on screen — and without
    /// needing screen-recording permission.
    private static func snap<V: View>(_ view: V, name: String, size: NSSize, in dir: String) {
        let hosting = NSHostingView(rootView: view.preferredColorScheme(.dark))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        window.isReleasedWhenClosed = false
        let appearance = NSAppearance(named: .darkAqua)
        window.appearance = appearance
        hosting.appearance = appearance

        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.4))
        hosting.layoutSubtreeIfNeeded()

        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            FileHandle.standardError.write(Data("snapshot failed: \(name)\n".utf8))
            window.close()
            return
        }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        }
        window.close()
    }

    // MARK: - synthetic state

    private static func demoModel(withData: Bool) -> AppModel {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("framescope-snapshot-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = (try? SessionStore(url: dir.appendingPathComponent("framescope.db")))
        let model = store.map { AppModel(store: $0) } ?? AppModel()

        model.devices = [DeviceInfo(serial: "39051FDJH003ZX", state: "device", model: "Pixel 8 Pro")]
        model.selectedSerial = "39051FDJH003ZX"
        model.packages = [PackageInfo(package: "com.miHoYo.GenshinImpact", foreground: true),
                          PackageInfo(package: "com.example.game", foreground: false)]
        model.selectedPackage = "com.miHoYo.GenshinImpact"

        guard withData else {
            model.captureHint = "Ready to capture."
            return model
        }

        var points: [ChartPoint] = []
        var last = Sample()
        for i in 0..<60 {
            let t = Double(i)
            let wobble = sin(t / 4) * 4 + (i % 11 == 0 ? -14 : 0)
            var p = ChartPoint(id: i, t: t)
            p.avg = 58 + wobble
            p.p90 = 52 + wobble * 0.7
            p.p99 = 41 + wobble * 0.5
            p.cpu = 38 + sin(t / 3) * 9
            p.gpu = 61 + cos(t / 5) * 7
            p.temp = 39 + t * 0.08
            points.append(p)

            var f = FrameMetrics()
            f.avgFps = p.avg ?? 0
            f.fpsP50 = 60
            f.fpsP90 = p.p90 ?? 0
            f.fpsP99 = p.p99 ?? 0
            f.totalFrames = 59
            f.droppedFrames = 3
            f.jankCount = 2
            f.bigJankCount = 1
            f.stutterPct = 4.8
            f.jankyFrames = 7
            f.timelineTotal = 59
            f.jankyPct = 11.9
            f.displayRefreshHz = 120
            f.renderHz = 60
            f.histogram = histogram()
            last.tMs = UInt64(i * 1000)
            last.frame = f
            last.layerName = "SurfaceView[com.miHoYo.GenshinImpact/com.miHoYo.GetMobileInfo.MainActivity]@0(BLAST)#1642"
            last.cpuPct = p.cpu
            last.cpuFreqMhz = 1980
            last.cpuNormPct = 26
            last.gpuPct = p.gpu
            last.gpuFreqMhz = 720
            last.memPssMb = 1683
            last.tempC = p.temp
            last.battTempC = 37.4
            last.battLevel = 78
            last.currentMa = 1240
            last.voltageV = 4.12
            last.powerMw = 5108
            last.netRxKbps = 88
            last.netTxKbps = 12
        }
        model.points = points
        model.histogram = histogram()
        model.lastSample = last
        model.layerLine = "Layer: " + (last.layerName ?? "")
        model.capturing = true
        model.captureHint = "Capturing… frames stream live below."
        model.sessions = [
            SessionMeta(id: 3, name: "n", device: "39051FDJH003ZX",
                        package: "com.miHoYo.GenshinImpact", layerMode: "auto",
                        startedAt: Int64(Date().timeIntervalSince1970) - 400,
                        endedAt: Int64(Date().timeIntervalSince1970) - 220,
                        intervalMs: 1000, sampleCount: 180, avgFps: 57.4),
            SessionMeta(id: 2, name: "n", device: "39051FDJH003ZX",
                        package: "com.example.game", layerMode: "package",
                        startedAt: Int64(Date().timeIntervalSince1970) - 8000,
                        endedAt: Int64(Date().timeIntervalSince1970) - 7940,
                        intervalMs: 500, sampleCount: 120, avgFps: 119.2),
        ]
        return model
    }

    private static func histogram() -> [HistBucket] {
        var out: [HistBucket] = []
        for ms in 0..<40 {
            let count: UInt64
            switch ms {
            case 15: count = 210
            case 16: count = 640
            case 17: count = 180
            case 18: count = 60
            case 20...24: count = 22
            case 30...36: count = 9
            default: count = ms == 0 ? 0 : 2
            }
            out.append(HistBucket(ms: UInt32(ms), count: count))
        }
        return out
    }
}
