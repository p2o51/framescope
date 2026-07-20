import Testing
import Foundation
@testable import FrameKit

private func tempStore() throws -> SessionStore {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("framescope-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return try SessionStore(url: dir.appendingPathComponent("framescope.db"))
}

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

@Test func sampleJSONMatchesTheRustWireFormat() throws {
    let encoder = JSONEncoder()
    let json = String(decoding: try encoder.encode(demoSample(t: 1000, fps: 59)), as: UTF8.self)
    // snake_case keys, and absent optionals written as explicit nulls
    for key in ["\"t_ms\"", "\"layer_name\"", "\"avg_fps\"", "\"fps_p50\"",
                "\"frametime_p90_ms\"", "\"big_jank_count\"", "\"janky_pct\"",
                "\"display_refresh_hz\"", "\"mem_pss_mb\"", "\"net_rx_kbps\"",
                "\"cpu_norm_pct\"", "\"batt_temp_c\""] {
        #expect(json.contains(key), "missing \(key)")
    }
    var bare = Sample()
    bare.tMs = 0
    let bareJSON = String(decoding: try encoder.encode(bare), as: UTF8.self)
    #expect(bareJSON.contains("\"frame\":null"))
    #expect(bareJSON.contains("\"cpu_pct\":null"))

    // …and it round-trips
    let back = try JSONDecoder().decode(Sample.self, from: Data(json.utf8))
    #expect(back == demoSample(t: 1000, fps: 59))
}

@Test func decodesLegacyRowsWithoutTheV2Fields() throws {
    // A sample written by the first Rust release: no fps_p50 / rates / net.
    let legacy = """
    {"t_ms":500,"layer_name":null,"frame":{"avg_fps":58.0,"fps_p90":55.0,"fps_p99":30.0,
    "frametime_p90_ms":18.0,"frametime_p99_ms":33.0,"total_frames":58,"dropped_frames":0,
    "jank_count":0,"big_jank_count":0,"stutter_pct":0.0,"janky_frames":0,"timeline_total":0,
    "janky_pct":0.0,"histogram":[]},"cpu_pct":null,"mem_pss_mb":null,"temp_c":null,
    "current_ma":null,"voltage_v":null,"power_mw":null}
    """
    let s = try JSONDecoder().decode(Sample.self, from: Data(legacy.utf8))
    #expect(s.tMs == 500)
    #expect(s.frame?.fpsP50 == 0)          // "recorded before P50 existed"
    #expect(s.frame?.displayRefreshHz == nil)
    #expect(s.netRxKbps == nil)
}

@Test func storeRoundTripsSessionsAndSamples() throws {
    let store = try tempStore()
    let config = StartConfig(serial: "emulator-5554", package: "com.example.game",
                             layerMode: .auto, intervalMs: 1000,
                             metrics: MetricToggles())
    let id = try store.createSession(config: config, name: "com.example.game · auto")
    try store.insert(sample: demoSample(t: 0, fps: 60), sessionID: id)
    try store.insert(sample: demoSample(t: 1000, fps: 58), sessionID: id)
    try store.finalizeSession(id)

    let sessions = try store.listSessions()
    #expect(sessions.count == 1)
    let meta = sessions[0]
    #expect(meta.package == "com.example.game")
    #expect(meta.layerMode == "auto")
    #expect(meta.sampleCount == 2)
    #expect(abs((meta.avgFps ?? 0) - 59) < 1e-6)
    #expect(meta.endedAt != nil)

    let samples = try store.samples(sessionID: id)
    #expect(samples.count == 2)
    #expect(samples[1].frame?.avgFps == 58)
    #expect(samples[0].frame?.histogram.count == 4)

    try store.deleteSession(id)
    #expect(try store.listSessions().isEmpty)
    #expect(try store.samples(sessionID: id).isEmpty)
}

@Test func csvHasTheSameColumnsAsTheRustExport() throws {
    let store = try tempStore()
    let config = StartConfig(serial: "x", package: "com.example.game",
                             layerMode: .auto, intervalMs: 500, metrics: MetricToggles())
    let id = try store.createSession(config: config, name: "n")
    try store.insert(sample: demoSample(t: 0, fps: 60), sessionID: id)

    let csv = try store.csv(sessionID: id)
    let lines = csv.split(separator: "\n", omittingEmptySubsequences: false)
    #expect(lines[0].split(separator: ",").count == 23)
    let row = lines[1].split(separator: ",", omittingEmptySubsequences: false)
    #expect(row.count == 23)
    #expect(row[0] == "0")               // t_ms is an integer column
    #expect(row[1] == "60.000")          // floats carry three decimals
    #expect(row[4] == "2")               // jank count
    #expect(row[22] == "3.250")          // net_tx_kbps
}

@Test func reportIsSelfContainedHTML() throws {
    let meta = SessionMeta(id: 7, name: "n", device: "emulator-5554",
                           package: "com.example.game", layerMode: "auto",
                           startedAt: 1_700_000_000, endedAt: 1_700_000_060,
                           intervalMs: 1000, sampleCount: 2, avgFps: 59)
    let html = Report.build(meta: meta,
                            samples: [demoSample(t: 0, fps: 60), demoSample(t: 1000, fps: 58)])
    #expect(html.hasPrefix("<!doctype html>"))
    #expect(html.contains("FrameScope session report"))
    #expect(html.contains("session #7"))
    #expect(html.contains("<polyline"))            // the line charts drew
    #expect(html.contains("<rect"))                // the histogram drew
    #expect(html.contains("data:font/woff2;base64,"))   // fonts embedded
    #expect(!html.contains("<script"))             // no runtime JS
    // energy = 1290 mW × 1 s = 0.358 mWh
    #expect(html.contains("0.4 mWh"))
}

@Test func qrPayloadMatchesAndroidsPairingFormat() {
    let a = QR.generate()
    #expect(a.service.hasPrefix("FrameScope-"))
    #expect(a.password.count == 12)
    #expect(a.payload == "WIFI:T:ADB;S:\(a.service);P:\(a.password);;")
    #expect(QR.generate().password != a.password)   // two codes differ
    #expect(QR.image(for: a.payload) != nil)
}

@Test func componentPackageParsing() {
    #expect(ADB.parseComponentPackage(
        "  mResumedActivity: ActivityRecord{9f2 u0 com.example.game/.MainActivity t42}")
        == "com.example.game")
    #expect(ADB.parseComponentPackage("mCurrentFocus=null") == nil)
}
