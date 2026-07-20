//! Parser and metric derivation for `dumpsys SurfaceFlinger --timestats`.
//! Port of `src-tauri/src/timestats.rs`.
//!
//! The dump has three parts:
//!   1. a global "Legacy stats" block (present-to-present histogram, etc.),
//!   2. a "Global aggregated jank payload (Timeline stats)" block, and
//!   3. one block per layer, each with `layerName`, `averageFPS`,
//!      per-layer FrameTimeline jank counts, and several histograms.
//!
//! Histograms are printed on a single line as `"<ms>ms=<count> ..."` with
//! non-uniform bucket widths (1 ms early, widening to 50 ms in the tail).

import Foundation

public struct Histogram: Sendable, Hashable {
    /// Buckets in ascending `ms` order, exactly as printed.
    public var buckets: [HistBucket]

    public init(buckets: [HistBucket] = []) { self.buckets = buckets }

    public var total: UInt64 { buckets.reduce(0) { $0 + $1.count } }

    /// Frame-time (ms) at cumulative percentile `p` (0.0...1.0).
    public func percentileMs(_ p: Double) -> Double {
        let total = self.total
        if total == 0 { return 0 }
        let target = UInt64((p * Double(total)).rounded(.up))
        var cum: UInt64 = 0
        for b in buckets {
            cum += b.count
            if cum >= target { return Double(max(b.ms, 1)) }
        }
        return buckets.last.map { Double(max($0.ms, 1)) } ?? 0
    }

    /// Number of frames whose bucket lower bound is >= `ms`.
    public func countGE(_ ms: UInt32) -> UInt64 {
        buckets.filter { $0.ms >= ms }.reduce(0) { $0 + $1.count }
    }

    /// Sum of `bucket_ms * count` for buckets with lower bound >= `minMs`.
    public func weightedTimeMs(_ minMs: UInt32) -> Double {
        buckets.filter { $0.ms >= minMs }
            .reduce(0) { $0 + Double($1.ms) * Double($1.count) }
    }

    /// Mean frame time (ms) across all buckets.
    public func meanMs() -> Double {
        let total = self.total
        if total == 0 { return 0 }
        return weightedTimeMs(0) / Double(total)
    }
}

public struct LayerStats: Sendable, Hashable {
    public var layerName: String
    public var packageName: String
    /// Owning app UID (parsed for completeness; not surfaced in the UI).
    public var uid: Int64?
    public var totalFrames: UInt64
    public var droppedFrames: UInt64
    public var averageFPS: Double
    public var present2present: Histogram
    public var timelineTotal: UInt64
    public var jankyFrames: UInt64
    /// From the `displayRefreshRate = N fps` / `renderRate = N fps` lines
    /// heading this layer's timeline group.
    public var displayRefreshHz: Double?
    public var renderHz: Double?
}

public struct ParsedTimeStats: Sendable, Hashable {
    public var layers: [LayerStats] = []
    public var globalTimelineTotal: UInt64 = 0
    public var globalJankyFrames: UInt64 = 0
    public var globalPresent: Histogram?
    public var globalRefreshHz: Double?
    public var globalRenderHz: Double?

    public init() {}
}

public enum TimeStats {

    // MARK: - small field helpers

    /// `"jankyFrames = 245"` with key `"jankyFrames"` -> `245`.
    static func fieldUInt(_ line: String, _ key: String) -> UInt64? {
        guard line.hasPrefix(key) else { return nil }
        var rest = Substring(line).dropFirst(key.count).drop(while: \.isWhitespace)
        guard rest.first == "=" else { return nil }
        rest = rest.dropFirst().drop(while: \.isWhitespace)
        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        return UInt64(digits)
    }

    static func fieldInt(_ line: String, _ key: String) -> Int64? {
        fieldUInt(line, key).map(Int64.init)
    }

    static func fieldDouble(_ line: String, _ key: String) -> Double? {
        guard line.hasPrefix(key) else { return nil }
        var rest = Substring(line).dropFirst(key.count).drop(while: \.isWhitespace)
        guard rest.first == "=" else { return nil }
        rest = rest.dropFirst().drop(while: \.isWhitespace)
        let num = rest.prefix { ($0.isASCII && $0.isNumber) || $0 == "." || $0 == "-" }
        return Double(num)
    }

    static func parseHistogram(_ line: String) -> Histogram {
        var buckets: [HistBucket] = []
        for tok in line.split(whereSeparator: \.isWhitespace) {
            guard let eq = tok.firstIndex(of: "=") else { continue }
            let msPart = tok[tok.startIndex..<eq]
            let countPart = tok[tok.index(after: eq)...]
            let msTrimmed = msPart.hasSuffix("ms") ? msPart.dropLast(2) : msPart
            if let ms = UInt32(msTrimmed), let count = UInt64(countPart) {
                buckets.append(HistBucket(ms: ms, count: count))
            }
        }
        return Histogram(buckets: buckets)
    }

    /// Extract a package name from a layer name such as
    /// `VRI-com.pkg/com.pkg.Main#455` or `SurfaceView[com.pkg/Activity]@0(BLAST)`.
    public static func packageFromLayer(_ name: String) -> String {
        var s = Substring(name)
        if let open = s.firstIndex(of: "["),
           let close = s[s.index(after: open)...].firstIndex(of: "]") {
            s = s[s.index(after: open)..<close]
        }
        let before = s.split(separator: "/", omittingEmptySubsequences: false).first ?? s
        let token = before.split(omittingEmptySubsequences: false,
                                 whereSeparator: { $0 == "-" || $0 == " " }).last ?? before
        return token.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - parse

    public static func parse(_ dump: String) -> ParsedTimeStats {
        let lines = dump.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var out = ParsedTimeStats()

        let firstLayer = lines.firstIndex { $0.drop(while: \.isWhitespace).hasPrefix("layerName =") }
        let globalEnd = firstLayer ?? lines.count

        // ---- global region ----
        var gotJank = false
        for i in 0..<globalEnd {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            if !gotJank {
                if let v = fieldUInt(t, "totalTimelineFrames") { out.globalTimelineTotal = v }
                if let v = fieldUInt(t, "jankyFrames") {
                    out.globalJankyFrames = v
                    gotJank = true
                }
            }
            if out.globalRefreshHz == nil, let v = fieldDouble(t, "displayRefreshRate") {
                out.globalRefreshHz = v
            }
            if out.globalRenderHz == nil, let v = fieldDouble(t, "renderRate") {
                out.globalRenderHz = v
            }
            if t.hasPrefix("presentToPresent histogram is as below:"), i + 1 < globalEnd {
                out.globalPresent = parseHistogram(lines[i + 1])
            }
        }

        // ---- per-layer blocks ----
        guard firstLayer != nil else { return out }
        let starts = lines.indices.filter {
            lines[$0].drop(while: \.isWhitespace).hasPrefix("layerName =")
        }
        for (k, s) in starts.enumerated() {
            let end = k + 1 < starts.count ? starts[k + 1] : lines.count
            let layerName = String(
                lines[s].trimmingCharacters(in: .whitespaces)
                    .dropFirst("layerName =".count)
            ).trimmingCharacters(in: .whitespaces)

            // uid and the refresh/render-rate group header appear a few lines
            // *before* layerName
            var uid: Int64?
            var refreshHz: Double?
            var renderHz: Double?
            for b in 1...8 {
                if s < b { break }
                let prev = lines[s - b].trimmingCharacters(in: .whitespaces)
                if uid == nil, let v = fieldInt(prev, "uid") { uid = v }
                if refreshHz == nil, let v = fieldDouble(prev, "displayRefreshRate") { refreshHz = v }
                if renderHz == nil, let v = fieldDouble(prev, "renderRate") { renderHz = v }
            }

            var pkg = ""
            var totalFrames: UInt64 = 0
            var droppedFrames: UInt64 = 0
            var averageFPS = 0.0
            var present = Histogram()
            var tlTotal: UInt64 = 0
            var janky: UInt64 = 0
            var gotLayerJank = false

            for i in s..<end {
                let t = lines[i].trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("packageName ="), pkg.isEmpty {
                    pkg = String(t.dropFirst("packageName =".count))
                        .trimmingCharacters(in: .whitespaces)
                }
                if let v = fieldUInt(t, "totalFrames") { totalFrames = v }
                if let v = fieldUInt(t, "droppedFrames") { droppedFrames = v }
                if let v = fieldDouble(t, "averageFPS") { averageFPS = v }
                if !gotLayerJank {
                    if let v = fieldUInt(t, "totalTimelineFrames") { tlTotal = v }
                    if let v = fieldUInt(t, "jankyFrames") {
                        janky = v
                        gotLayerJank = true
                    }
                }
                if t.hasPrefix("present2present histogram is as below:"), i + 1 < end {
                    present = parseHistogram(lines[i + 1])
                }
            }

            if pkg.isEmpty { pkg = packageFromLayer(layerName) }

            out.layers.append(LayerStats(
                layerName: layerName,
                packageName: pkg,
                uid: uid,
                totalFrames: totalFrames,
                droppedFrames: droppedFrames,
                averageFPS: averageFPS,
                present2present: present,
                timelineTotal: tlTotal,
                jankyFrames: janky,
                displayRefreshHz: refreshHz,
                renderHz: renderHz))
        }

        return out
    }

    // MARK: - layer selection

    static func isGameLayer(_ l: LayerStats) -> Bool {
        let n = l.layerName
        return n.contains("SurfaceView") || n.contains("BLAST")
            || n.contains("GLSurfaceView") || n.contains("SurfaceTexture")
    }

    static func layerMatchesPackage(_ l: LayerStats, _ package: String) -> Bool {
        if package.isEmpty { return false }
        return l.packageName == package || l.layerName.contains(package)
    }

    /// Choose the layer to report on given the selected package and mode.
    public static func selectLayer(_ parsed: ParsedTimeStats,
                                   package: String,
                                   mode: LayerMode) -> LayerStats? {
        switch mode {
        case .global:
            return nil
        case .package:
            return parsed.layers
                .filter { layerMatchesPackage($0, package) }
                .maxByFrames()
        case .auto:
            // Prefer a game surface for the package, then any layer for the
            // package, then the busiest game surface on the device.
            let pkgLayers = parsed.layers.filter { layerMatchesPackage($0, package) }
            if let g = pkgLayers.filter(isGameLayer).maxByFrames() { return g }
            if let a = pkgLayers.maxByFrames() { return a }
            return parsed.layers.filter(isGameLayer).maxByFrames()
        }
    }

    // MARK: - metrics

    /// Derive frame metrics from a layer's present-to-present histogram plus
    /// its FrameTimeline jank counts.
    public static func metrics(from l: LayerStats) -> FrameMetrics {
        metricsFromParts(avgFps: l.averageFPS,
                         totalFrames: l.totalFrames,
                         droppedFrames: l.droppedFrames,
                         hist: l.present2present,
                         timelineTotal: l.timelineTotal,
                         jankyFrames: l.jankyFrames,
                         displayRefreshHz: l.displayRefreshHz,
                         renderHz: l.renderHz)
    }

    /// Derive frame metrics for whole-display mode from global stats.
    public static func metricsFromGlobal(_ p: ParsedTimeStats) -> FrameMetrics? {
        guard let hist = p.globalPresent, hist.total != 0 else { return nil }
        let mean = hist.meanMs()
        let avgFps = mean > 0 ? 1000.0 / mean : 0
        return metricsFromParts(avgFps: avgFps,
                                totalFrames: hist.total,
                                droppedFrames: 0,
                                hist: hist,
                                timelineTotal: p.globalTimelineTotal,
                                jankyFrames: p.globalJankyFrames,
                                displayRefreshHz: p.globalRefreshHz,
                                renderHz: p.globalRenderHz)
    }

    static func metricsFromParts(avgFps: Double,
                                 totalFrames: UInt64,
                                 droppedFrames: UInt64,
                                 hist: Histogram,
                                 timelineTotal: UInt64,
                                 jankyFrames: UInt64,
                                 displayRefreshHz: Double?,
                                 renderHz: Double?) -> FrameMetrics {
        let ftP50 = hist.percentileMs(0.50)
        let ftP90 = hist.percentileMs(0.90)
        let ftP99 = hist.percentileMs(0.99)
        let totalTime = hist.weightedTimeMs(0)
        let jankTime = hist.weightedTimeMs(84)

        var m = FrameMetrics()
        m.avgFps = avgFps
        m.fpsP50 = ftP50 > 0 ? 1000.0 / ftP50 : 0
        m.fpsP90 = ftP90 > 0 ? 1000.0 / ftP90 : 0
        m.fpsP99 = ftP99 > 0 ? 1000.0 / ftP99 : 0
        m.frametimeP90Ms = ftP90
        m.frametimeP99Ms = ftP99
        m.totalFrames = totalFrames
        m.droppedFrames = droppedFrames
        m.jankCount = hist.countGE(84)
        m.bigJankCount = hist.countGE(125)
        m.stutterPct = totalTime > 0 ? jankTime / totalTime * 100.0 : 0
        m.jankyFrames = jankyFrames
        m.timelineTotal = timelineTotal
        m.jankyPct = timelineTotal > 0
            ? Double(jankyFrames) / Double(timelineTotal) * 100.0 : 0
        m.displayRefreshHz = displayRefreshHz
        m.renderHz = renderHz
        m.histogram = hist.buckets
        return m
    }
}

private extension Array where Element == LayerStats {
    /// Busiest layer by frame count. Rust's `max_by_key` keeps the *last*
    /// maximum on ties, so this does too.
    func maxByFrames() -> LayerStats? {
        var best: LayerStats?
        for l in self where best == nil || l.totalFrames >= best!.totalFrames {
            best = l
        }
        return best
    }
}
