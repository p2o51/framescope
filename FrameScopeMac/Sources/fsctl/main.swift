//! Headless verifier for the Swift port — drives FrameKit without any UI so
//! the numbers can be diffed against the Rust/Tauri build.
//!
//!   fsctl devices                          adb devices -l
//!   fsctl packages <serial>                third-party packages, foreground first
//!   fsctl parse <dump.txt> [pkg] [mode]    parse a saved timestats dump
//!   fsctl probe <serial> [pkg] [mode]      one live timestats window
//!   fsctl metrics <serial> <pkg>           one extended-metrics tick
//!   fsctl capture <serial> <pkg> [secs]    record a real session into the DB
//!   fsctl sessions                         list recorded sessions
//!   fsctl csv <id> [out.csv]               export a session to CSV
//!   fsctl report <id> [out.html]           export the HTML report
//!   fsctl qr                               print a pairing payload

import FrameKit
import Foundation

func die(_ msg: String) -> Never {
    FileHandle.standardError.write(Data((msg + "\n").utf8))
    exit(1)
}

func f(_ v: Double?, _ d: Int = 1) -> String {
    guard let v else { return "—" }
    return String(format: "%.\(d)f", v)
}

func printFrame(_ m: FrameMetrics?, layer: String?) {
    guard let m else {
        print("  no frames for the selection in this window")
        return
    }
    print("  layer:      \(layer ?? "(whole display)")")
    print("  avg fps:    \(f(m.avgFps))   P50 \(f(m.fpsP50))  P90 \(f(m.fpsP90))  1% low \(f(m.fpsP99))")
    print("  frames:     \(m.totalFrames) total, \(m.droppedFrames) dropped")
    print("  jank:       \(m.jankCount) >84ms · \(m.bigJankCount) >125ms · stutter \(f(m.stutterPct))%")
    print("  janky:      \(m.jankyFrames)/\(m.timelineTotal) = \(f(m.jankyPct))%")
    print("  rates:      render \(f(m.renderHz, 0)) Hz · panel \(f(m.displayRefreshHz, 0)) Hz")
    let top = m.histogram.filter { $0.count > 0 }.prefix(8)
        .map { "\($0.ms)ms=\($0.count)" }.joined(separator: " ")
    print("  histogram:  \(top)")
}

func printSystem(_ s: SystemSample) {
    print("  cpu:        \(f(s.cpuPct))% · \(f(s.cpuFreqMhz, 0)) MHz · norm \(f(s.cpuNormPct))%")
    print("  gpu:        \(f(s.gpuPct))% · \(f(s.gpuFreqMhz, 0)) MHz")
    print("  mem:        \(f(s.memPssMb, 0)) MB PSS")
    print("  temp:       cpu \(f(s.tempC)) °C · battery \(f(s.battTempC)) °C · level \(f(s.battLevel, 0))%")
    print("  power:      \(f(s.currentMa, 0)) mA × \(f(s.voltageV, 2)) V = \(f(s.powerMw, 0)) mW")
    print("  net:        ↓\(f(s.netRxKbps)) ↑\(f(s.netTxKbps)) KB/s")
}

let args = Array(CommandLine.arguments.dropFirst())
let cmd = args.first ?? "help"

do {
    switch cmd {
    case "devices":
        print("adb: \(ADB.path())")
        let devices = try ADB.listDevices()
        if devices.isEmpty { print("no devices") }
        for d in devices { print("  \(d.label)") }

    case "packages":
        guard args.count >= 2 else { die("usage: fsctl packages <serial>") }
        for p in try ADB.listPackages(args[1]) {
            print((p.foreground ? "★ " : "  ") + p.package)
        }

    case "parse":
        guard args.count >= 2 else { die("usage: fsctl parse <dump.txt> [pkg] [mode]") }
        let dump = try String(contentsOfFile: args[1], encoding: .utf8)
        let pkg = args.count > 2 ? args[2] : ""
        let mode = LayerMode(rawValue: args.count > 3 ? args[3] : "auto") ?? .auto
        let parsed = TimeStats.parse(dump)
        print("layers: \(parsed.layers.count) · global timeline \(parsed.globalJankyFrames)/\(parsed.globalTimelineTotal)")
        for l in parsed.layers {
            print("  · \(l.layerName)  [\(l.packageName)]  \(l.totalFrames) frames, \(f(l.averageFPS)) fps")
        }
        if mode == .global {
            printFrame(TimeStats.metricsFromGlobal(parsed), layer: nil)
        } else if let l = TimeStats.selectLayer(parsed, package: pkg, mode: mode) {
            printFrame(TimeStats.metrics(from: l), layer: l.layerName)
        } else {
            print("  no layer selected for \(pkg) in \(mode.rawValue) mode")
        }

    case "probe":
        guard args.count >= 2 else { die("usage: fsctl probe <serial> [pkg] [mode]") }
        let serial = args[1]
        let pkg = args.count > 2 ? args[2] : (ADB.foregroundPackage(serial) ?? "")
        let mode = LayerMode(rawValue: args.count > 3 ? args[3] : "auto") ?? .auto
        print("probing \(pkg) on \(serial) (\(mode.rawValue))…")
        _ = try ADB.shell(serial, "dumpsys SurfaceFlinger --timestats -enable -clear")
        Thread.sleep(forTimeInterval: 2)
        let dump = try ADB.shell(serial, "dumpsys SurfaceFlinger --timestats -dump -clear")
        _ = try? ADB.shell(serial, "dumpsys SurfaceFlinger --timestats -disable")
        let parsed = TimeStats.parse(dump)
        print("layers: \(parsed.layers.count)")
        for l in parsed.layers where l.totalFrames > 0 {
            print("  · \(l.layerName)  [\(l.packageName)]  \(l.totalFrames) frames, \(f(l.averageFPS)) fps")
        }
        if mode == .global {
            printFrame(TimeStats.metricsFromGlobal(parsed), layer: nil)
        } else if let l = TimeStats.selectLayer(parsed, package: pkg, mode: mode) {
            printFrame(TimeStats.metrics(from: l), layer: l.layerName)
        }

    case "metrics":
        guard args.count >= 3 else { die("usage: fsctl metrics <serial> <pkg>") }
        let state = CpuState()
        _ = SystemMetrics.collect(serial: args[1], package: args[2],
                                  toggles: MetricToggles(), state: state)
        Thread.sleep(forTimeInterval: 1)
        let s = SystemMetrics.collect(serial: args[1], package: args[2],
                                      toggles: MetricToggles(), state: state)
        printSystem(s)

    case "capture":
        guard args.count >= 3 else { die("usage: fsctl capture <serial> <pkg> [secs]") }
        let secs = args.count > 3 ? (Double(args[3]) ?? 10) : 10
        let store = SessionStore.shared
        let controller = CaptureController(store: store)
        let config = StartConfig(serial: args[1], package: args[2], layerMode: .auto,
                                 intervalMs: 1000, metrics: MetricToggles())
        let done = DispatchSemaphore(value: 0)
        let id = try controller.start(config: config) { event in
            switch event {
            case .sample(let s):
                print("t=\(s.tMs)ms fps=\(f(s.frame?.avgFps)) cpu=\(f(s.cpuPct))% "
                      + "gpu=\(f(s.gpuPct))% mem=\(f(s.memPssMb, 0))MB temp=\(f(s.tempC))°C")
            case .error(let m):
                print("error: \(m)")
            case .ended(let id):
                print("session #\(id) finalized")
                done.signal()
            }
        }
        print("recording session #\(id) for \(Int(secs))s → \(store.url.path)")
        Thread.sleep(forTimeInterval: secs)
        controller.stop()
        _ = done.wait(timeout: .now() + 15)

    case "sessions":
        let store = SessionStore.shared
        print("db: \(store.url.path)")
        let sessions = try store.listSessions()
        if sessions.isEmpty { print("no sessions") }
        for s in sessions {
            let when = Date(timeIntervalSince1970: Double(s.startedAt))
            let dur = s.durationSec.map { "\($0)s" } ?? "—"
            print("  #\(s.id)  \(s.package)  \(when)  \(s.sampleCount) samples · \(dur) · \(f(s.avgFps)) fps")
        }

    case "csv":
        guard args.count >= 2, let id = Int64(args[1]) else { die("usage: fsctl csv <id> [out.csv]") }
        let path = args.count > 2 ? args[2] : "framescope-session-\(id).csv"
        try SessionStore.shared.exportCSV(sessionID: id, to: path)
        print("wrote \(path)")

    case "report":
        guard args.count >= 2, let id = Int64(args[1]) else { die("usage: fsctl report <id> [out.html]") }
        let store = SessionStore.shared
        guard let meta = try store.listSessions().first(where: { $0.id == id }) else {
            die("no session #\(id)")
        }
        let samples = try store.samples(sessionID: id)
        guard !samples.isEmpty else { die("session #\(id) has no samples") }
        let path = args.count > 2 ? args[2] : "framescope-report-\(id).html"
        try Report.build(meta: meta, samples: samples)
            .write(toFile: path, atomically: true, encoding: .utf8)
        print("wrote \(path) (\(samples.count) samples)")

    case "selftest":
        runSelftest()

    case "qr":
        let info = QR.generate()
        print("service:  \(info.service)")
        print("password: \(info.password)")
        print("payload:  \(info.payload)")

    default:
        print("""
        fsctl — headless FrameScope verifier

          fsctl devices                       list adb devices
          fsctl packages <serial>             third-party packages, foreground first
          fsctl parse <dump.txt> [pkg] [mode] parse a saved timestats dump
          fsctl probe <serial> [pkg] [mode]   one live 2 s timestats window
          fsctl metrics <serial> <pkg>        one extended-metrics tick
          fsctl capture <serial> <pkg> [secs] record a session into the database
          fsctl sessions                      list recorded sessions
          fsctl csv <id> [out.csv]            export a session to CSV
          fsctl report <id> [out.html]        export the HTML report
          fsctl qr                            print a QR pairing payload
          fsctl selftest                      run the parity checks
        """)
    }
} catch {
    die("error: \(error.localizedDescription)")
}
