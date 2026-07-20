//! Parity self-test — the Rust `#[cfg(test)]` cases ported over, plus store,
//! CSV, report and QR checks. Lives in the CLI rather than a test target so it
//! runs on a bare Command Line Tools install (no XCTest, no swift-testing).
//!
//!   swift run fsctl selftest

import FrameKit
import Foundation

private final class Checker {
    var passed = 0
    var failures: [String] = []
    private var group = ""

    func section(_ name: String) {
        group = name
        print("\n\(name)")
    }

    func check(_ label: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
        if condition {
            passed += 1
            print("  ✓ \(label)")
        } else {
            let d = detail()
            failures.append("\(group) › \(label)" + (d.isEmpty ? "" : " — \(d)"))
            print("  ✗ \(label)" + (d.isEmpty ? "" : " — \(d)"))
        }
    }

    func equal<T: Equatable>(_ label: String, _ actual: T, _ expected: T) {
        check(label, actual == expected, "got \(actual), expected \(expected)")
    }

    func close(_ label: String, _ actual: Double?, _ expected: Double, _ eps: Double = 1e-6) {
        let got = actual.map { "\($0)" } ?? "nil"
        check(label, actual != nil && abs(actual! - expected) < eps,
              "got \(got), expected \(expected)")
    }
}

/// The same fixture the Rust parser tests use, so both ports are pinned to
/// identical expected numbers.
private let sampleDump = """
SurfaceFlinger TimeStats:
Legacy stats are as follows:
totalFrames = 366
missedFrames = 90
presentToPresent histogram is as below:
0ms=1 16ms=200 17ms=100 33ms=40 84ms=3 125ms=2 300ms=1

Global aggregated jank payload (Timeline stats):
totalTimelineFrames = 369
jankyFrames = 245
sfLongCpuJankyFrames = 52

displayRefreshRate = 60 fps
renderRate = 60 fps
uid = 10235
layerName = SurfaceView[com.example.game/com.example.game.Main]@0(BLAST)#1
packageName =
gameMode = Unsupported
totalFrames = 300
droppedFrames = 5
Jank payload for this layer:
totalTimelineFrames = 300
jankyFrames = 60
sfLongCpuJankyFrames = 10
averageFPS = 58.5
present2present histogram is as below:
0ms=0 16ms=250 17ms=30 33ms=15 84ms=3 125ms=1 300ms=1
latch2present histogram is as below:
0ms=0 16ms=1

"""

private func demoSample(t: UInt64, fps: Double) -> Sample {
    var f = FrameMetrics()
    f.avgFps = fps
    f.fpsP50 = fps
    f.fpsP90 = fps - 2
    f.fpsP99 = fps - 8
    f.totalFrames = 60
    f.droppedFrames = 1
    f.jankCount = 2
    f.bigJankCount = 1
    f.stutterPct = 3.5
    f.jankyFrames = 6
    f.timelineTotal = 60
    f.jankyPct = 10
    f.displayRefreshHz = 120
    f.renderHz = 60
    f.histogram = [HistBucket(ms: 0, count: 0), HistBucket(ms: 16, count: 55),
                   HistBucket(ms: 33, count: 4), HistBucket(ms: 84, count: 1)]

    var s = Sample()
    s.tMs = t
    s.layerName = "SurfaceView[com.example.game/Main]@0(BLAST)#1"
    s.frame = f
    s.cpuPct = 42.5
    s.memPssMb = 512
    s.tempC = 44.5
    s.currentMa = 300
    s.voltageV = 4.3
    s.powerMw = 1290
    s.cpuFreqMhz = 1800
    s.cpuNormPct = 31
    s.gpuPct = 60
    s.gpuFreqMhz = 396
    s.battTempC = 35.7
    s.battLevel = 90
    s.netRxKbps = 12.5
    s.netTxKbps = 3.25
    return s
}

func runSelftest() -> Never {
    let c = Checker()

    // ---------------------------------------------------------------- timestats
    c.section("timestats parser")
    let p = TimeStats.parse(sampleDump)
    c.equal("global totalTimelineFrames", p.globalTimelineTotal, 369)
    c.equal("global jankyFrames", p.globalJankyFrames, 245)
    c.equal("layer count", p.layers.count, 1)
    if let l = p.layers.first {
        c.equal("packageName falls back to the layer name", l.packageName, "com.example.game")
        c.equal("totalFrames", l.totalFrames, 300)
        c.equal("droppedFrames", l.droppedFrames, 5)
        c.equal("layer timelineTotal", l.timelineTotal, 300)
        c.equal("layer jankyFrames", l.jankyFrames, 60)
        c.close("averageFPS", l.averageFPS, 58.5)
        c.equal("present2present total", l.present2present.total, 300)
        c.close("displayRefreshRate from the group header", l.displayRefreshHz, 60)
        c.close("renderRate from the group header", l.renderHz, 60)
    }

    c.section("derived metrics")
    if let l = p.layers.first {
        let m = TimeStats.metrics(from: l)
        c.equal("jank >84ms", m.jankCount, 5)            // 3+1+1
        c.equal("bigJank >125ms", m.bigJankCount, 2)     // 1+1
        c.check("janky % ≈ 20", m.jankyPct > 19.9 && m.jankyPct < 20.1, "got \(m.jankyPct)")
        c.check("P99 ≤ P90", m.fpsP99 > 0 && m.fpsP99 <= m.fpsP90)
        c.close("P50 = 1000/16ms", m.fpsP50, 62.5)
        c.check("P50 ≥ P90 ≥ P99", m.fpsP50 >= m.fpsP90 && m.fpsP90 >= m.fpsP99)
        c.close("refresh rate carried through", m.displayRefreshHz, 60)
    }
    let g = TimeStats.metricsFromGlobal(p)
    c.equal("whole-display frame total", g?.totalFrames, 347)   // 1+200+100+40+3+2+1
    c.equal("whole-display timeline total", g?.timelineTotal, 369)

    c.section("layer selection")
    c.check("auto picks the game surface",
            TimeStats.selectLayer(p, package: "com.example.game", mode: .auto)?
                .layerName.contains("SurfaceView") == true)
    c.check("global mode selects no layer",
            TimeStats.selectLayer(p, package: "com.example.game", mode: .global) == nil)
    c.equal("package from SurfaceView[…]",
            TimeStats.packageFromLayer("SurfaceView[com.example.game/com.example.game.Main]@0(BLAST)#1"),
            "com.example.game")
    c.equal("package from VRI-…",
            TimeStats.packageFromLayer("VRI-com.pkg.app/com.pkg.app.Main#455"), "com.pkg.app")

    c.section("histogram percentiles")
    let h = Histogram(buckets: [HistBucket(ms: 0, count: 0),
                                HistBucket(ms: 16, count: 90),
                                HistBucket(ms: 33, count: 10)])
    c.equal("total", h.total, 100)
    c.equal("P50", h.percentileMs(0.50), 16)
    c.equal("P90", h.percentileMs(0.90), 16)
    c.equal("P99", h.percentileMs(0.99), 33)
    c.equal("a 0 ms bucket still reports 1 ms",
            Histogram(buckets: [HistBucket(ms: 0, count: 5)]).percentileMs(0.5), 1)

    // ------------------------------------------------------------ system metrics
    c.section("system metrics parser")
    let combinedOut = """
    PID=1234
    STAT=1234 (com.game) S 1 2 3 4 5 6 7 8 9 10 100 50 0 0 20 0 8 0
    AGG=cpu  100 0 200 5000 10 0 5 0 0 0
    CUR=302343
    VOL=4372000
    BTMP=357
    BLVL=90
    FRQ=422000:2246000:2
    FRQ=3052000:3052000:3
    GPUP=
    GPUB=
    GPUR=
    GPUF=396000000
    NET=Inter-|   Receive
    NET= face |bytes    packets
    NET=    lo: 999999 10 0 0 0 0 0 0 999999 10 0 0 0 0 0 0
    NET= wlan0: 1048576 100 0 0 0 0 0 0 524288 50 0 0 0 0 0 0
    NET= rmnet0: 2048 2 0 0 0 0 0 0 1024 1 0 0 0 0 0 0
    """
    let cm = SystemMetrics.parseCombined(combinedOut)
    c.equal("utime+stime from /proc/pid/stat", cm.procJiffies, 150)
    c.equal("battery temp (deci-°C)", cm.battTempDeci, 357)
    c.equal("battery level", cm.battLevel, 90)
    c.equal("cpufreq policies", cm.freqs.count, 2)
    c.equal("no GPU busy source on Tensor", cm.gpuBusyPct, nil)
    c.equal("GPU clock", cm.gpuFreqHz, 396_000_000)
    c.equal("net rx excludes lo", cm.netRx, 1_048_576 + 2048)
    c.equal("net tx excludes lo", cm.netTx, 524_288 + 1024)

    c.equal("pct \"57\"", SystemMetrics.parsePct("57"), 57)
    c.equal("pct \"57 %\"", SystemMetrics.parsePct("57 %"), 57)
    c.equal("pct \"57%\"", SystemMetrics.parsePct("57%"), 57)
    c.equal("pct \" 57 %\"", SystemMetrics.parsePct(" 57 %"), 57)
    c.equal("pct \"\"", SystemMetrics.parsePct(""), nil)
    c.equal("Adreno busy/total pair",
            SystemMetrics.parseCombined("GPUR=250 1000").gpuBusyPct, 25)
    c.equal("power-collapsed GPU reads 0%",
            SystemMetrics.parseCombined("GPUR=0 0").gpuBusyPct, 0)

    let qc = SystemMetrics.parseCombined("""
    NET= rmnet_data0: 1000 1 0 0 0 0 0 0 500 1 0 0 0 0 0 0
    NET= rmnet_ipa0: 1000 1 0 0 0 0 0 0 500 1 0 0 0 0 0 0
    """)
    c.equal("Qualcomm aggregator not double-counted (rx)", qc.netRx, 1000)
    c.equal("Qualcomm aggregator not double-counted (tx)", qc.netTx, 500)

    if let (cur, max) = SystemMetrics.weightedFreq([(1000, 2000, 2), (3000, 4000, 2)]) {
        c.close("core-weighted current freq", cur, 2000, 1e-9)
        c.close("core-weighted max freq", max, 3000, 1e-9)
    } else {
        c.check("core-weighted freq", false)
    }

    c.equal("thermal prefers mType=0 sensors", SystemMetrics.parseThermal("""
    \tTemperature{mValue=56.0, mType=-1, mName=thb_hda, mStatus=0}
    \tTemperature{mValue=51.0, mType=0, mName=LITTLE, mStatus=0}
    \tTemperature{mValue=48.0, mType=0, mName=BIG, mStatus=0}
    \tTemperature{mValue=-9485.0, mType=-1, mName=USB-MINUS-CHARGING, mStatus=0}
    """), 51.0)

    let st = CpuState()
    c.equal("first CPU tick only primes the baseline",
            SystemMetrics.computeCPU(st, 100, 1000), nil)
    c.equal("CPU% from the jiffy delta", SystemMetrics.computeCPU(st, 150, 2000), 5.0)
    let netState = CpuState()
    let firstNet = SystemMetrics.computeNet(netState, 1024, 512)
    c.check("first network tick only primes the baseline",
            firstNet.0 == nil && firstNet.1 == nil)
    Thread.sleep(forTimeInterval: 0.1)
    let secondNet = SystemMetrics.computeNet(netState, 1024 + 10_240, 512)
    c.check("throughput ≈ 100 KB/s over 0.1 s",
            (secondNet.0 ?? 0) > 50 && (secondNet.0 ?? 0) < 200, "got \(secondNet.0 ?? -1)")
    c.equal("idle direction reads zero", secondNet.1, 0)

    c.equal("foreground component parsing", ADB.parseComponentPackage(
        "  mResumedActivity: ActivityRecord{9f2 u0 com.example.game/.MainActivity t42}"),
        "com.example.game")
    c.equal("no component in the line", ADB.parseComponentPackage("mCurrentFocus=null"), nil)

    // --------------------------------------------------------------- wire format
    c.section("sample JSON (shared with the Rust build)")
    let encoder = JSONEncoder()
    let json = (try? encoder.encode(demoSample(t: 1000, fps: 59)))
        .map { String(decoding: $0, as: UTF8.self) } ?? ""
    for key in ["t_ms", "layer_name", "avg_fps", "fps_p50", "frametime_p90_ms",
                "big_jank_count", "janky_pct", "display_refresh_hz", "mem_pss_mb",
                "net_rx_kbps", "cpu_norm_pct", "batt_temp_c"] {
        c.check("key \(key)", json.contains("\"\(key)\""))
    }
    let bareJSON = (try? encoder.encode(Sample()))
        .map { String(decoding: $0, as: UTF8.self) } ?? ""
    c.check("absent frame is an explicit null", bareJSON.contains("\"frame\":null"))
    c.check("absent metric is an explicit null", bareJSON.contains("\"cpu_pct\":null"))
    let roundTrip = try? JSONDecoder().decode(Sample.self, from: Data(json.utf8))
    c.check("round-trips", roundTrip == demoSample(t: 1000, fps: 59))

    let legacy = """
    {"t_ms":500,"layer_name":null,"frame":{"avg_fps":58.0,"fps_p90":55.0,"fps_p99":30.0,
    "frametime_p90_ms":18.0,"frametime_p99_ms":33.0,"total_frames":58,"dropped_frames":0,
    "jank_count":0,"big_jank_count":0,"stutter_pct":0.0,"janky_frames":0,"timeline_total":0,
    "janky_pct":0.0,"histogram":[]},"cpu_pct":null,"mem_pss_mb":null,"temp_c":null,
    "current_ma":null,"voltage_v":null,"power_mw":null}
    """
    if let old = try? JSONDecoder().decode(Sample.self, from: Data(legacy.utf8)) {
        c.equal("v1 row decodes", old.tMs, 500)
        c.equal("missing fps_p50 defaults to 0", old.frame?.fpsP50, 0)
        c.equal("missing refresh rate stays nil", old.frame?.displayRefreshHz, nil)
        c.equal("missing network stays nil", old.netRxKbps, nil)
    } else {
        c.check("v1 row decodes", false)
    }

    // -------------------------------------------------------------------- store
    c.section("session store")
    do {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("framescope-selftest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try SessionStore(url: dir.appendingPathComponent("framescope.db"))

        let config = StartConfig(serial: "emulator-5554", package: "com.example.game",
                                 layerMode: .auto, intervalMs: 1000, metrics: MetricToggles())
        let id = try store.createSession(config: config, name: "com.example.game · auto")
        try store.insert(sample: demoSample(t: 0, fps: 60), sessionID: id)
        try store.insert(sample: demoSample(t: 1000, fps: 58), sessionID: id)
        try store.finalizeSession(id)

        let sessions = try store.listSessions()
        c.equal("one session listed", sessions.count, 1)
        if let meta = sessions.first {
            c.equal("package", meta.package, "com.example.game")
            c.equal("layer mode", meta.layerMode, "auto")
            c.equal("sample count", meta.sampleCount, 2)
            c.close("session avg fps", meta.avgFps, 59)
            c.check("finalized", meta.endedAt != nil)
        }
        let samples = try store.samples(sessionID: id)
        c.equal("samples reload", samples.count, 2)
        c.equal("second sample fps", samples.last?.frame?.avgFps, 58)
        c.equal("histogram survives the round trip", samples.first?.frame?.histogram.count, 4)

        let csv = try store.csv(sessionID: id)
        let lines = csv.split(separator: "\n", omittingEmptySubsequences: false)
        c.equal("csv columns", lines[0].split(separator: ",").count, 23)
        let row = lines[1].split(separator: ",", omittingEmptySubsequences: false)
        c.equal("csv row cells", row.count, 23)
        c.equal("t_ms is an integer cell", String(row[0]), "0")
        c.equal("floats carry three decimals", String(row[1]), "60.000")
        c.equal("jank cell", String(row[4]), "2")
        c.equal("net_tx cell", String(row[22]), "3.250")

        let meta = sessions[0]
        let html = Report.build(meta: meta, samples: samples)
        c.check("report is a full document", html.hasPrefix("<!doctype html>"))
        c.check("report names the session", html.contains("session #\(meta.id)"))
        c.check("line charts drew", html.contains("<polyline"))
        c.check("histogram drew", html.contains("<rect"))
        c.check("fonts embedded", html.contains("data:font/woff2;base64,"))
        c.check("no runtime JS", !html.contains("<script"))
        c.check("energy integrated", html.contains("mWh"))

        try store.deleteSession(id)
        c.check("delete removes the session", try store.listSessions().isEmpty)
        c.check("delete removes its samples", try store.samples(sessionID: id).isEmpty)
    } catch {
        c.check("store round trip", false, "\(error)")
    }

    // ----------------------------------------------------------------------- QR
    c.section("QR pairing")
    let qr = QR.generate()
    c.check("service name", qr.service.hasPrefix("FrameScope-"))
    c.equal("password length", qr.password.count, 12)
    c.equal("payload", qr.payload, "WIFI:T:ADB;S:\(qr.service);P:\(qr.password);;")
    c.check("codes are unique", QR.generate().password != qr.password)
    c.check("renders a bitmap", QR.image(for: qr.payload) != nil)

    // --------------------------------------------------------------------- done
    print("")
    if c.failures.isEmpty {
        print("✓ \(c.passed) checks passed")
        exit(0)
    }
    print("✗ \(c.failures.count) of \(c.passed + c.failures.count) checks failed:")
    for f in c.failures { print("   · \(f)") }
    exit(1)
}
