//! Types shared across FrameKit and the app — a 1:1 port of
//! `src-tauri/src/model.rs`. The JSON encoding is a compatibility contract:
//! `Sample` blobs are stored in the same SQLite file the Rust build writes, so
//! the wire names stay snake_case and optionals are always emitted as `null`.

import Foundation

public struct DeviceInfo: Codable, Sendable, Hashable, Identifiable {
    public var serial: String
    public var state: String
    public var model: String?

    public var id: String { serial }

    public init(serial: String, state: String, model: String?) {
        self.serial = serial
        self.state = state
        self.model = model
    }

    /// "Pixel 8 (39051FDJH003ZX)" — plus the state when it isn't `device`.
    public var label: String {
        let base = "\(model ?? serial) (\(serial))"
        return state == "device" ? base : base + " · " + state
    }
}

public struct PackageInfo: Codable, Sendable, Hashable, Identifiable {
    public var package: String
    public var foreground: Bool

    public var id: String { package }

    public init(package: String, foreground: Bool) {
        self.package = package
        self.foreground = foreground
    }
}

public struct HistBucket: Codable, Sendable, Hashable {
    public var ms: UInt32
    public var count: UInt64

    public init(ms: UInt32, count: UInt64) {
        self.ms = ms
        self.count = count
    }
}

/// One window's worth of frame statistics derived from timestats.
public struct FrameMetrics: Codable, Sendable, Hashable {
    public var avgFps: Double = 0
    public var fpsP90: Double = 0
    public var fpsP99: Double = 0
    public var frametimeP90Ms: Double = 0
    public var frametimeP99Ms: Double = 0
    public var totalFrames: UInt64 = 0
    public var droppedFrames: UInt64 = 0
    /// Approximate jank: frames with present-to-present > 84 ms (2 film frames).
    public var jankCount: UInt64 = 0
    /// Approximate big-jank: frames with present-to-present > 125 ms.
    public var bigJankCount: UInt64 = 0
    /// Approximate stutter: long-frame time / total frame time (%).
    public var stutterPct: Double = 0
    /// SurfaceFlinger FrameTimeline janky-frame count (precise, Android 12+).
    public var jankyFrames: UInt64 = 0
    public var timelineTotal: UInt64 = 0
    public var jankyPct: Double = 0
    /// Median FPS from the same cumulative-distribution method as P90/P99.
    public var fpsP50: Double = 0
    /// Panel refresh rate / app render rate reported by SurfaceFlinger (Hz).
    public var displayRefreshHz: Double?
    public var renderHz: Double?
    public var histogram: [HistBucket] = []

    public init() {}

    enum CodingKeys: String, CodingKey {
        case avgFps = "avg_fps"
        case fpsP90 = "fps_p90"
        case fpsP99 = "fps_p99"
        case frametimeP90Ms = "frametime_p90_ms"
        case frametimeP99Ms = "frametime_p99_ms"
        case totalFrames = "total_frames"
        case droppedFrames = "dropped_frames"
        case jankCount = "jank_count"
        case bigJankCount = "big_jank_count"
        case stutterPct = "stutter_pct"
        case jankyFrames = "janky_frames"
        case timelineTotal = "timeline_total"
        case jankyPct = "janky_pct"
        case fpsP50 = "fps_p50"
        case displayRefreshHz = "display_refresh_hz"
        case renderHz = "render_hz"
        case histogram
    }

    /// Written by hand rather than synthesized: rows recorded by earlier
    /// releases predate `fps_p50` and the refresh-rate fields, and the
    /// synthesized decoder ignores property defaults for missing keys.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        avgFps = try c.decodeIfPresent(Double.self, forKey: .avgFps) ?? 0
        fpsP90 = try c.decodeIfPresent(Double.self, forKey: .fpsP90) ?? 0
        fpsP99 = try c.decodeIfPresent(Double.self, forKey: .fpsP99) ?? 0
        frametimeP90Ms = try c.decodeIfPresent(Double.self, forKey: .frametimeP90Ms) ?? 0
        frametimeP99Ms = try c.decodeIfPresent(Double.self, forKey: .frametimeP99Ms) ?? 0
        totalFrames = try c.decodeIfPresent(UInt64.self, forKey: .totalFrames) ?? 0
        droppedFrames = try c.decodeIfPresent(UInt64.self, forKey: .droppedFrames) ?? 0
        jankCount = try c.decodeIfPresent(UInt64.self, forKey: .jankCount) ?? 0
        bigJankCount = try c.decodeIfPresent(UInt64.self, forKey: .bigJankCount) ?? 0
        stutterPct = try c.decodeIfPresent(Double.self, forKey: .stutterPct) ?? 0
        jankyFrames = try c.decodeIfPresent(UInt64.self, forKey: .jankyFrames) ?? 0
        timelineTotal = try c.decodeIfPresent(UInt64.self, forKey: .timelineTotal) ?? 0
        jankyPct = try c.decodeIfPresent(Double.self, forKey: .jankyPct) ?? 0
        fpsP50 = try c.decodeIfPresent(Double.self, forKey: .fpsP50) ?? 0
        displayRefreshHz = try c.decodeIfPresent(Double.self, forKey: .displayRefreshHz)
        renderHz = try c.decodeIfPresent(Double.self, forKey: .renderHz)
        histogram = try c.decodeIfPresent([HistBucket].self, forKey: .histogram) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(avgFps, forKey: .avgFps)
        try c.encode(fpsP90, forKey: .fpsP90)
        try c.encode(fpsP99, forKey: .fpsP99)
        try c.encode(frametimeP90Ms, forKey: .frametimeP90Ms)
        try c.encode(frametimeP99Ms, forKey: .frametimeP99Ms)
        try c.encode(totalFrames, forKey: .totalFrames)
        try c.encode(droppedFrames, forKey: .droppedFrames)
        try c.encode(jankCount, forKey: .jankCount)
        try c.encode(bigJankCount, forKey: .bigJankCount)
        try c.encode(stutterPct, forKey: .stutterPct)
        try c.encode(jankyFrames, forKey: .jankyFrames)
        try c.encode(timelineTotal, forKey: .timelineTotal)
        try c.encode(jankyPct, forKey: .jankyPct)
        try c.encode(fpsP50, forKey: .fpsP50)
        try c.encodeOptional(displayRefreshHz, forKey: .displayRefreshHz)
        try c.encodeOptional(renderHz, forKey: .renderHz)
        try c.encode(histogram, forKey: .histogram)
    }

    /// The rate to show next to the FPS hero: render rate, else panel refresh.
    public var effectiveHz: Double? {
        let hz = renderHz ?? displayRefreshHz
        return (hz ?? 0) > 0 ? hz : nil
    }
}

public struct Sample: Codable, Sendable, Hashable {
    public var tMs: UInt64 = 0
    public var layerName: String?
    public var frame: FrameMetrics?
    public var cpuPct: Double?
    public var memPssMb: Double?
    public var tempC: Double?
    public var currentMa: Double?
    public var voltageV: Double?
    public var powerMw: Double?
    /// Core-count-weighted mean of per-cluster scaling_cur_freq (MHz).
    public var cpuFreqMhz: Double?
    /// PerfDog-style normalised CPU%: usage × (weighted cur/max frequency).
    public var cpuNormPct: Double?
    /// GPU busy % (Adreno kgsl / Mali gpu_busy; unavailable on Tensor).
    public var gpuPct: Double?
    public var gpuFreqMhz: Double?
    public var battTempC: Double?
    public var battLevel: Double?
    /// Device-wide wlan/cellular throughput (KB/s), diffed per window.
    public var netRxKbps: Double?
    public var netTxKbps: Double?

    public init() {}

    enum CodingKeys: String, CodingKey {
        case tMs = "t_ms"
        case layerName = "layer_name"
        case frame
        case cpuPct = "cpu_pct"
        case memPssMb = "mem_pss_mb"
        case tempC = "temp_c"
        case currentMa = "current_ma"
        case voltageV = "voltage_v"
        case powerMw = "power_mw"
        case cpuFreqMhz = "cpu_freq_mhz"
        case cpuNormPct = "cpu_norm_pct"
        case gpuPct = "gpu_pct"
        case gpuFreqMhz = "gpu_freq_mhz"
        case battTempC = "batt_temp_c"
        case battLevel = "batt_level"
        case netRxKbps = "net_rx_kbps"
        case netTxKbps = "net_tx_kbps"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tMs = try c.decodeIfPresent(UInt64.self, forKey: .tMs) ?? 0
        layerName = try c.decodeIfPresent(String.self, forKey: .layerName)
        frame = try c.decodeIfPresent(FrameMetrics.self, forKey: .frame)
        cpuPct = try c.decodeIfPresent(Double.self, forKey: .cpuPct)
        memPssMb = try c.decodeIfPresent(Double.self, forKey: .memPssMb)
        tempC = try c.decodeIfPresent(Double.self, forKey: .tempC)
        currentMa = try c.decodeIfPresent(Double.self, forKey: .currentMa)
        voltageV = try c.decodeIfPresent(Double.self, forKey: .voltageV)
        powerMw = try c.decodeIfPresent(Double.self, forKey: .powerMw)
        cpuFreqMhz = try c.decodeIfPresent(Double.self, forKey: .cpuFreqMhz)
        cpuNormPct = try c.decodeIfPresent(Double.self, forKey: .cpuNormPct)
        gpuPct = try c.decodeIfPresent(Double.self, forKey: .gpuPct)
        gpuFreqMhz = try c.decodeIfPresent(Double.self, forKey: .gpuFreqMhz)
        battTempC = try c.decodeIfPresent(Double.self, forKey: .battTempC)
        battLevel = try c.decodeIfPresent(Double.self, forKey: .battLevel)
        netRxKbps = try c.decodeIfPresent(Double.self, forKey: .netRxKbps)
        netTxKbps = try c.decodeIfPresent(Double.self, forKey: .netTxKbps)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(tMs, forKey: .tMs)
        try c.encodeOptional(layerName, forKey: .layerName)
        try c.encodeOptional(frame, forKey: .frame)
        try c.encodeOptional(cpuPct, forKey: .cpuPct)
        try c.encodeOptional(memPssMb, forKey: .memPssMb)
        try c.encodeOptional(tempC, forKey: .tempC)
        try c.encodeOptional(currentMa, forKey: .currentMa)
        try c.encodeOptional(voltageV, forKey: .voltageV)
        try c.encodeOptional(powerMw, forKey: .powerMw)
        try c.encodeOptional(cpuFreqMhz, forKey: .cpuFreqMhz)
        try c.encodeOptional(cpuNormPct, forKey: .cpuNormPct)
        try c.encodeOptional(gpuPct, forKey: .gpuPct)
        try c.encodeOptional(gpuFreqMhz, forKey: .gpuFreqMhz)
        try c.encodeOptional(battTempC, forKey: .battTempC)
        try c.encodeOptional(battLevel, forKey: .battLevel)
        try c.encodeOptional(netRxKbps, forKey: .netRxKbps)
        try c.encodeOptional(netTxKbps, forKey: .netTxKbps)
    }
}

public struct MetricToggles: Codable, Sendable, Hashable {
    public var cpu: Bool
    public var mem: Bool
    public var temp: Bool
    public var power: Bool
    public var net: Bool

    public init(cpu: Bool = true, mem: Bool = true, temp: Bool = true,
                power: Bool = true, net: Bool = true) {
        self.cpu = cpu
        self.mem = mem
        self.temp = temp
        self.power = power
        self.net = net
    }
}

/// "auto" | "package" | "global" — matches the Rust string protocol.
public enum LayerMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case auto, package, global

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: "Auto (best game surface)"
        case .package: "Match package"
        case .global: "Whole display"
        }
    }
}

public struct StartConfig: Codable, Sendable, Hashable {
    public var serial: String
    public var package: String
    public var layerMode: LayerMode
    public var intervalMs: UInt64
    public var metrics: MetricToggles

    public init(serial: String, package: String, layerMode: LayerMode,
                intervalMs: UInt64, metrics: MetricToggles) {
        self.serial = serial
        self.package = package
        self.layerMode = layerMode
        self.intervalMs = intervalMs
        self.metrics = metrics
    }

    enum CodingKeys: String, CodingKey {
        case serial, package, metrics
        case layerMode = "layer_mode"
        case intervalMs = "interval_ms"
    }
}

public struct QrPairInfo: Sendable, Hashable {
    public var service: String
    public var password: String
    /// The `WIFI:T:ADB;S:…;P:…;;` payload the phone's camera reads.
    public var payload: String

    public init(service: String, password: String, payload: String) {
        self.service = service
        self.password = password
        self.payload = payload
    }
}

public struct QrPairStatus: Sendable, Hashable {
    public enum State: String, Sendable { case waiting, paired, connected, error }

    public var state: State
    public var message: String
    public var serial: String?

    public init(state: State, message: String, serial: String? = nil) {
        self.state = state
        self.message = message
        self.serial = serial
    }
}

public struct SessionMeta: Codable, Sendable, Hashable, Identifiable {
    public var id: Int64
    public var name: String
    public var device: String
    public var package: String
    public var layerMode: String
    public var startedAt: Int64
    public var endedAt: Int64?
    public var intervalMs: Int64
    public var sampleCount: Int64
    public var avgFps: Double?

    public init(id: Int64, name: String, device: String, package: String,
                layerMode: String, startedAt: Int64, endedAt: Int64?,
                intervalMs: Int64, sampleCount: Int64, avgFps: Double?) {
        self.id = id
        self.name = name
        self.device = device
        self.package = package
        self.layerMode = layerMode
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.intervalMs = intervalMs
        self.sampleCount = sampleCount
        self.avgFps = avgFps
    }

    /// Wall-clock length in seconds, once the session has been finalized.
    public var durationSec: Int64? {
        endedAt.map { $0 - startedAt }
    }
}

// MARK: - Coding helpers

extension KeyedEncodingContainer {
    /// Always writes the key — `null` when the value is absent — so the Rust
    /// backend, whose fields are not all `#[serde(default)]`, can read it back.
    mutating func encodeOptional<T: Encodable>(_ value: T?, forKey key: Key) throws {
        if let value {
            try encode(value, forKey: key)
        } else {
            try encodeNil(forKey: key)
        }
    }
}

/// Errors surfaced to the UI as plain messages, matching the Rust `Result<_, String>`.
public struct FrameScopeError: Error, LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
