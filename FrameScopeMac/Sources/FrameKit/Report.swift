//! Self-contained HTML session report: summary table + pure-SVG charts, with
//! the app's fonts embedded as data URIs. No runtime JS in the output.
//! Port of `src/report.ts`.

import Foundation

public enum Report {

    private enum C {
        static let bg = "#0a0f1c"
        static let surface = "#111a2c"
        static let border = "rgba(255,255,255,0.07)"
        static let text = "#e8eaf2"
        static let muted = "#8a92a6"
        static let accent = "#c0c1ff"
        static let p90 = "#6fb89b"
        static let p99 = "#dd8e6a"
        static let gpu = "#9b9de0"
        static let temp = "#d3a45e"
    }

    // MARK: - small stat helpers

    static func vals(_ xs: [Double?]) -> [Double] {
        xs.compactMap { $0 }.filter { $0.isFinite }
    }

    static func mean(_ xs: [Double]) -> Double? {
        xs.isEmpty ? nil : xs.reduce(0, +) / Double(xs.count)
    }

    static func stddev(_ xs: [Double]) -> Double? {
        guard xs.count >= 2, let m = mean(xs) else { return nil }
        return (xs.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(xs.count)).squareRoot()
    }

    static func fmt(_ v: Double?, _ d: Int = 1, _ suffix: String = "") -> String {
        guard let v, v.isFinite else { return "—" }
        return String(format: "%.\(d)f", v) + suffix
    }

    /// JavaScript-style number → string (no trailing `.0`).
    static func num(_ v: Double) -> String {
        guard v.isFinite else { return "0" }
        if v == v.rounded(), abs(v) < 1e15 { return String(Int64(v)) }
        var s = String(format: "%.6f", v)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    // MARK: - SVG chart builders

    struct Series {
        var label: String
        var color: String
        var data: [Double?]
    }

    /// Multi-line chart with left axis; skips gaps, marks lone points.
    static func lineChart(_ t: [Double], _ series: [Series], height: Double = 220) -> String {
        let W = 960.0
        let padL = 44.0, padR = 12.0, padT = 10.0, padB = 24.0
        let all = vals(series.flatMap(\.data))
        if t.isEmpty || all.isEmpty { return #"<div class="empty">no data</div>"# }

        let tMin = t[0]
        let tMax = t.last! == 0 ? 1 : t.last!
        var yMin = all.min()!
        var yMax = all.max()!
        if yMax == yMin {
            yMax += 1
            yMin -= 1
        }
        let yPad = (yMax - yMin) * 0.08
        let dataMin = yMin
        yMin -= yPad
        yMax += yPad
        // never pad below zero for non-negative data
        if dataMin >= 0 && yMin < 0 { yMin = 0 }

        let X = { (x: Double) in padL + ((x - tMin) / ((tMax - tMin) == 0 ? 1 : (tMax - tMin))) * (W - padL - padR) }
        let Y = { (y: Double) in padT + (1 - (y - yMin) / (yMax - yMin)) * (height - padT - padB) }

        var g = ""
        // grid + y labels (4 steps)
        for i in 0...4 {
            let yv = yMin + (yMax - yMin) * Double(i) / 4
            let y = Y(yv)
            g += #"<line x1="\#(num(padL))" y1="\#(num(y))" x2="\#(num(W - padR))" y2="\#(num(y))" stroke="\#(C.border)"/>"#
            g += #"<text x="\#(num(padL - 6))" y="\#(num(y + 3))" text-anchor="end" class="ax">\#(String(format: "%.0f", yv))</text>"#
        }
        // x labels (6 steps)
        for i in 0...6 {
            let tv = tMin + (tMax - tMin) * Double(i) / 6
            g += #"<text x="\#(num(X(tv)))" y="\#(num(height - 6))" text-anchor="middle" class="ax">\#(String(format: "%.0f", tv))s</text>"#
        }
        for s in series {
            // split into contiguous runs so gaps stay visible
            var run: [String] = []
            var runs: [[String]] = []
            for (i, v) in s.data.enumerated() {
                guard let v, v.isFinite, i < t.count else {
                    if !run.isEmpty { runs.append(run) }
                    run = []
                    continue
                }
                run.append(String(format: "%.1f,%.1f", X(t[i]), Y(v)))
            }
            if !run.isEmpty { runs.append(run) }
            for r in runs {
                if r.count == 1 {
                    let xy = r[0].split(separator: ",")
                    g += #"<circle cx="\#(xy[0])" cy="\#(xy[1])" r="2.5" fill="\#(s.color)"/>"#
                } else {
                    g += #"<polyline points="\#(r.joined(separator: " "))" fill="none" stroke="\#(s.color)" stroke-width="1.8" stroke-linejoin="round" stroke-linecap="round"/>"#
                }
            }
        }
        return #"<svg viewBox="0 0 \#(num(W)) \#(num(height))" xmlns="http://www.w3.org/2000/svg">\#(g)</svg>"#
    }

    static func histChart(_ hist: [HistBucket], height: Double = 200) -> String {
        var shownMax = 0
        for (i, b) in hist.enumerated() where b.count > 0 { shownMax = i }
        let shown = Array(hist.prefix(min(hist.count, shownMax + 3)))
        let total = shown.reduce(0) { $0 + $1.count }
        if total == 0 { return #"<div class="empty">no data</div>"# }

        let W = 960.0
        let padL = 44.0, padR = 12.0, padT = 10.0, padB = 34.0
        let peak = Double(shown.map(\.count).max() ?? 1)
        let bw = (W - padL - padR) / Double(shown.count)
        var g = ""
        for i in 0...3 {
            let yv = peak * Double(i) / 3
            let y = padT + (1 - yv / peak) * (height - padT - padB)
            g += #"<line x1="\#(num(padL))" y1="\#(num(y))" x2="\#(num(W - padR))" y2="\#(num(y))" stroke="\#(C.border)"/>"#
            g += #"<text x="\#(num(padL - 6))" y="\#(num(y + 3))" text-anchor="end" class="ax">\#(num(yv.rounded()))</text>"#
        }
        let labelEvery = max(1, Int((Double(shown.count) / 14).rounded(.up)))
        for (i, b) in shown.enumerated() {
            let h = Double(b.count) / peak * (height - padT - padB)
            let x = padL + Double(i) * bw
            if b.count > 0 {
                g += #"<rect x="\#(String(format: "%.1f", x + bw * 0.08))" y="\#(String(format: "%.1f", height - padB - h))" width="\#(String(format: "%.1f", bw * 0.84))" height="\#(String(format: "%.1f", h))" fill="\#(C.accent)55" stroke="\#(C.accent)" stroke-width="0.8"/>"#
            }
            if i % labelEvery == 0 {
                g += #"<text x="\#(String(format: "%.1f", x + bw / 2))" y="\#(num(height - 8))" text-anchor="middle" class="ax">\#(b.ms)ms</text>"#
            }
        }
        return #"<svg viewBox="0 0 \#(num(W)) \#(num(height))" xmlns="http://www.w3.org/2000/svg">\#(g)</svg>"#
    }

    // MARK: - fonts

    /// The bundled woff2 faces as `data:` URIs, so the report stays offline.
    static func fontDataURI(_ name: String) -> String {
        guard let url = Bundle.module.url(forResource: name, withExtension: "woff2"),
              let data = try? Data(contentsOf: url) else { return "" }
        return "data:font/woff2;base64," + data.base64EncodedString()
    }

    // MARK: - report

    public static func build(meta: SessionMeta, samples: [Sample]) -> String {
        let t = samples.map { Double($0.tMs) / 1000.0 }
        let framed = samples.filter { $0.frame != nil }
        let avg = vals(framed.map { $0.frame!.avgFps })
        let durS = samples.last.map { Double($0.tMs) / 1000.0 } ?? 0

        // energy: integrate power over sample gaps
        var energyMwh = 0.0
        var havePower = false
        for i in 1..<max(samples.count, 1) {
            if let p = samples[i].powerMw {
                havePower = true
                energyMwh += p * Double(samples[i].tMs - samples[i - 1].tMs) / 3_600_000.0
            }
        }
        let battLevels = vals(samples.map(\.battLevel))
        let battDrop = battLevels.count >= 2 ? battLevels[0] - battLevels[battLevels.count - 1] : nil

        let lastF = framed.last?.frame
        let hz = lastF.flatMap { $0.renderHz ?? $0.displayRefreshHz }

        func sumRow(_ label: String, _ value: String, _ note: String = "") -> String {
            #"<tr><td>\#(esc(label))</td><td class="num">\#(value)</td><td class="note">\#(esc(note))</td></tr>"#
        }

        let jankTotal = framed.reduce(0) { $0 + $1.frame!.jankCount }
        let bigJankTotal = framed.reduce(0) { $0 + $1.frame!.bigJankCount }
        let droppedTotal = framed.reduce(0) { $0 + $1.frame!.droppedFrames }
        let frameTotal = framed.reduce(0) { $0 + $1.frame!.totalFrames }
        let jankyPcts = vals(framed.filter { $0.frame!.timelineTotal > 0 }.map { $0.frame!.jankyPct })

        let cpuVals = vals(samples.map(\.cpuPct))
        let memVals = vals(samples.map(\.memPssMb))
        let tempVals = vals(samples.map(\.tempC))
        let battTempVals = vals(samples.map(\.battTempC))
        let gpuVals = vals(samples.map(\.gpuPct))

        let rows = [
            sumRow("Avg FPS", fmt(mean(avg)), "mean of window averages"),
            sumRow("Min / Max FPS",
                   "\(fmt(avg.min())) / \(fmt(avg.max()))",
                   "worst / best window"),
            sumRow("P50 / P90 / 1% Low",
                   "\(fmt(mean(vals(framed.map { $0.frame!.fpsP50 }).filter { $0 > 0 }))) / "
                   + "\(fmt(mean(vals(framed.map { $0.frame!.fpsP90 })))) / "
                   + "\(fmt(mean(vals(framed.map { $0.frame!.fpsP99 }))))",
                   "histogram cumulative-distribution method"),
            sumRow("Var(FPS)", fmt(stddev(avg)), "std-dev of window FPS"),
            sumRow("Refresh rate", hz.map { String(format: "%.0f Hz", $0) } ?? "—",
                   "render / panel rate"),
            sumRow("Frames", String(frameTotal), "\(droppedTotal) dropped"),
            sumRow("Jank / BigJank", "\(jankTotal) / \(bigJankTotal)",
                   ">84ms / >125ms (approx)"),
            sumRow("Janky frames", fmt(mean(jankyPcts), 1, "%"),
                   "SurfaceFlinger FrameTimeline"),
            sumRow("Stutter", fmt(mean(vals(framed.map { $0.frame!.stutterPct })), 1, "%"),
                   "long-frame time ratio (approx)"),
            sumRow("CPU",
                   "\(fmt(mean(cpuVals)))% · \(fmt(mean(vals(samples.map { $0.cpuFreqMhz.map { $0 / 1000 } })), 2)) GHz",
                   "peak \(fmt(cpuVals.max()))% · norm \(fmt(mean(vals(samples.map(\.cpuNormPct)))))%"),
            sumRow("GPU",
                   gpuVals.isEmpty
                     ? fmt(mean(vals(samples.map(\.gpuFreqMhz))), 0, " MHz")
                     : fmt(mean(gpuVals), 1, "%"),
                   "busy % where the SoC exposes it"),
            sumRow("Memory (PSS)", fmt(mean(memVals), 0, " MB"),
                   "peak \(fmt(memVals.max(), 0, " MB"))"),
            sumRow("Temperature", "\(fmt(tempVals.max())) °C",
                   "battery peak \(fmt(battTempVals.max())) °C"),
            sumRow("Power", fmt(mean(vals(samples.map(\.powerMw))), 0, " mW"),
                   havePower
                     ? "energy \(String(format: "%.1f", energyMwh)) mWh"
                       + (battDrop.map { d in
                            " · battery " + (d >= 0 ? "−" + String(format: "%.0f", d)
                                                    : "+" + String(format: "%.0f", -d)) + "%"
                          } ?? "")
                     : ""),
            sumRow("Network",
                   "↓\(fmt(mean(vals(samples.map(\.netRxKbps))), 1)) · ↑\(fmt(mean(vals(samples.map(\.netTxKbps))), 1)) KB/s",
                   "device-wide wifi+cellular"),
        ].joined()

        let fpsSvg = lineChart(t, [
            Series(label: "avg", color: C.accent, data: samples.map { $0.frame?.avgFps }),
            Series(label: "P90", color: C.p90, data: samples.map { $0.frame?.fpsP90 }),
            Series(label: "1% low", color: C.p99, data: samples.map { $0.frame?.fpsP99 }),
        ])
        let sysSvg = lineChart(t, [
            Series(label: "CPU %", color: C.p90, data: samples.map(\.cpuPct)),
            Series(label: "GPU %", color: C.gpu, data: samples.map(\.gpuPct)),
            Series(label: "Temp °C", color: C.temp, data: samples.map(\.tempC)),
        ])
        let pwrSvg = lineChart(t, [
            Series(label: "Power mW", color: C.p99, data: samples.map(\.powerMw)),
        ])
        var lastHist: [HistBucket] = []
        for s in framed where !(s.frame!.histogram.isEmpty) { lastHist = s.frame!.histogram }

        let df = DateFormatter()
        df.dateStyle = .short
        df.timeStyle = .medium
        let started = df.string(from: Date(timeIntervalSince1970: Double(meta.startedAt)))

        func leg(_ items: [(String, String)]) -> String {
            #"<span class="leg">"# + items.map {
                #"<span><i style="background:\#($0.1)"></i>\#(esc($0.0))</span>"#
            }.joined() + "</span>"
        }

        let gsf = fontDataURI("GoogleSansFlex-latin")
        let jbm = fontDataURI("JetBrainsMono-latin")

        return """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>FrameScope report — \(esc(meta.package))</title>
        <style>
        @font-face{font-family:"Google Sans Flex";font-weight:400 700;font-display:swap;src:url(\(gsf)) format("woff2")}
        @font-face{font-family:"JetBrains Mono";font-weight:400 600;font-display:swap;src:url(\(jbm)) format("woff2")}
        :root{color-scheme:dark}
        *{box-sizing:border-box}
        body{margin:0;background:\(C.bg);color:\(C.text);font:14px/1.5 "Google Sans Flex",system-ui,sans-serif;-webkit-font-smoothing:antialiased}
        .wrap{max-width:1020px;margin:0 auto;padding:36px 28px 64px}
        h1{font-size:21px;letter-spacing:-.01em;margin:0}
        h2{font-size:14px;margin:0 0 10px}
        .sub{color:\(C.muted);font-size:12.5px;margin:6px 0 26px}
        .sub .num{color:\(C.text)}
        .num{font-family:"JetBrains Mono",monospace;font-variant-numeric:tabular-nums}
        .card{background:\(C.surface);border:1px solid \(C.border);border-radius:14px;padding:18px 20px;margin-bottom:16px}
        table{width:100%;border-collapse:collapse;font-size:13px}
        td{padding:7px 10px;border-top:1px solid \(C.border)}
        tr:first-child td{border-top:0}
        td:first-child{color:\(C.muted);width:170px}
        td.note{color:\(C.muted);font-size:11.5px;text-align:right}
        svg{width:100%;height:auto;display:block}
        .ax{fill:\(C.muted);font:10px "JetBrains Mono",monospace}
        .chart-head{display:flex;align-items:baseline;gap:14px;margin-bottom:8px}
        .leg{display:inline-flex;gap:12px;font:11px "JetBrains Mono",monospace;color:\(C.muted)}
        .leg i{display:inline-block;width:8px;height:3px;border-radius:2px;margin-right:5px;vertical-align:middle}
        .empty{color:\(C.muted);font-size:12px;padding:20px 0}
        .foot{color:\(C.muted);font-size:11px;margin-top:28px}
        @media print{body{background:#fff;color:#111}.card{border-color:#ddd;background:#fff}}
        </style></head><body><div class="wrap">
        <h1>FrameScope session report</h1>
        <p class="sub"><span class="num">\(esc(meta.package))</span> · \(esc(meta.device)) · \(started) · <span class="num">\(String(format: "%.0f", durS))s</span> · \(samples.count) samples @ \(meta.intervalMs)ms · layer mode: \(esc(meta.layerMode))</p>
        <div class="card"><h2>Summary</h2><table>\(rows)</table></div>
        <div class="card"><div class="chart-head"><h2>Frame rate</h2>\(leg([("avg", C.accent), ("P90", C.p90), ("1% low", C.p99)]))</div>\(fpsSvg)</div>
        <div class="card"><div class="chart-head"><h2>System</h2>\(leg([("CPU %", C.p90), ("GPU %", C.gpu), ("Temp °C", C.temp)]))</div>\(sysSvg)</div>
        <div class="card"><div class="chart-head"><h2>Power</h2>\(leg([("mW", C.p99)]))</div>\(pwrSvg)</div>
        <div class="card"><div class="chart-head"><h2>Frame-time distribution</h2><span class="leg">present-to-present · last window</span></div>\(histChart(lastHist))</div>
        <p class="foot">Generated by FrameScope · SurfaceFlinger timestats profiler · session #\(meta.id)</p>
        </div></body></html>
        """
    }
}
