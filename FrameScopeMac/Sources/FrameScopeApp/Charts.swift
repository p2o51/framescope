//! The three live charts, rebuilt on Swift Charts with the same shapes and
//! colours the uPlot version used (`src/charts.ts`).

import Charts
import FrameKit
import SwiftUI

// MARK: - shared bits

/// A gap-spanning line series: `nil` windows are dropped and the line bridges
/// them, matching uPlot's `spanGaps: true`.
private struct Line: Identifiable {
    let id: String
    let color: Color
    let points: [(t: Double, v: Double)]
    var width: CGFloat = 2
}

private func series(_ label: String, _ color: Color, _ width: CGFloat,
                    _ points: [ChartPoint], _ key: KeyPath<ChartPoint, Double?>) -> Line {
    Line(id: label, color: color,
         points: points.compactMap { p in p[keyPath: key].map { (p.t, $0) } },
         width: width)
}

/// The y-axis label column drawn next to a chart whose own axis is hidden, so
/// two overlaid charts can share one plot rectangle exactly.
private struct YAxisLabels: View {
    let domain: ClosedRange<Double>
    let color: Color
    let alignment: HorizontalAlignment
    var steps = 4

    var body: some View {
        GeometryReader { geo in
            ZStack {
                ForEach(0...steps, id: \.self) { i in
                    let value = domain.upperBound
                        - (domain.upperBound - domain.lowerBound) * Double(i) / Double(steps)
                    Text(value.formatted(.number.precision(.fractionLength(0))))
                        .font(FS.mono(10))
                        .foregroundStyle(color)
                        .frame(maxWidth: .infinity,
                               alignment: alignment == .leading ? .trailing : .leading)
                        .position(x: geo.size.width / 2,
                                  y: geo.size.height * Double(i) / Double(steps))
                }
            }
        }
        .frame(width: 34)
    }
}

private func niceDomain(_ values: [Double], fallback: ClosedRange<Double>) -> ClosedRange<Double> {
    let vs = values.filter(\.isFinite)
    guard let lo = vs.min(), let hi = vs.max() else { return fallback }
    if lo == hi { return (lo - 1)...(hi + 1) }
    let pad = (hi - lo) * 0.08
    return (lo >= 0 ? max(0, lo - pad) : lo - pad)...(hi + pad)
}

private struct GridAndX: ViewModifier {
    let xDomain: ClosedRange<Double>
    var showX: Bool

    func body(content: Content) -> some View {
        content
            .chartXScale(domain: xDomain)
            .chartYAxis(.hidden)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 6)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 1))
                        .foregroundStyle(FS.grid)
                    if showX, let v = value.as(Double.self) {
                        AxisValueLabel {
                            Text("\(Int(v))s")
                                .font(FS.mono(10))
                                .foregroundStyle(FS.muted)
                        }
                    }
                }
            }
    }
}

// MARK: - frame-rate chart

struct FPSChart: View {
    let points: [ChartPoint]

    private var lines: [Line] {
        [series("Avg", FS.cAvg, 2.25, points, \.avg),
         series("P90", FS.cP90, 2, points, \.p90),
         series("1% Low", FS.cP99, 2, points, \.p99)]
    }

    var body: some View {
        let xDomain = xRange(points)
        let yDomain = niceDomain(lines.flatMap { $0.points.map(\.v) }, fallback: 0...60)
        HStack(spacing: 6) {
            YAxisLabels(domain: yDomain, color: FS.muted, alignment: .leading)
            Chart {
                ForEach(lines) { line in
                    ForEach(Array(line.points.enumerated()), id: \.offset) { _, p in
                        LineMark(x: .value("t", p.t), y: .value("fps", p.v),
                                 series: .value("s", line.id))
                            .foregroundStyle(line.color)
                            .lineStyle(StrokeStyle(lineWidth: line.width,
                                                   lineCap: .round, lineJoin: .round))
                        if line.points.count == 1 {
                            PointMark(x: .value("t", p.t), y: .value("fps", p.v))
                                .foregroundStyle(line.color)
                                .symbolSize(28)
                        }
                    }
                }
            }
            .chartYScale(domain: yDomain)
            .modifier(GridAndX(xDomain: xDomain, showX: points.count > 1))
        }
    }
}

// MARK: - system chart (CPU/GPU on the left, temperature on the right)

struct SystemChart: View {
    let points: [ChartPoint]

    var body: some View {
        let xDomain = xRange(points)
        let load = [series("CPU %", FS.cCPU, 2, points, \.cpu),
                    series("GPU %", FS.cGPU, 2, points, \.gpu)]
        let temp = series("Temp °C", FS.cTemp, 2, points, \.temp)
        let loadDomain = niceDomain(load.flatMap { $0.points.map(\.v) }, fallback: 0...100)
        let tempDomain = niceDomain(temp.points.map(\.v), fallback: 0...60)

        HStack(spacing: 6) {
            YAxisLabels(domain: loadDomain, color: FS.cCPU, alignment: .leading)
            ZStack {
                // Two overlaid plots share one rectangle: both hide their own
                // y axis, so the geometry matches and the labels live outside.
                Chart {
                    ForEach(load) { line in
                        ForEach(Array(line.points.enumerated()), id: \.offset) { _, p in
                            LineMark(x: .value("t", p.t), y: .value("pct", p.v),
                                     series: .value("s", line.id))
                                .foregroundStyle(line.color)
                                .lineStyle(StrokeStyle(lineWidth: line.width,
                                                       lineCap: .round, lineJoin: .round))
                        }
                    }
                }
                .chartYScale(domain: loadDomain)
                .modifier(GridAndX(xDomain: xDomain, showX: points.count > 1))

                Chart {
                    ForEach(Array(temp.points.enumerated()), id: \.offset) { _, p in
                        LineMark(x: .value("t", p.t), y: .value("°C", p.v))
                            .foregroundStyle(FS.cTemp)
                            .lineStyle(StrokeStyle(lineWidth: 2,
                                                   lineCap: .round, lineJoin: .round))
                    }
                }
                .chartYScale(domain: tempDomain)
                .chartXScale(domain: xDomain)
                .chartYAxis(.hidden)
                .chartXAxis(.hidden)
            }
            YAxisLabels(domain: tempDomain, color: FS.cTemp, alignment: .trailing)
        }
    }
}

// MARK: - frame-time distribution

struct HistogramChart: View {
    let buckets: [HistBucket]

    /// Same window the web chart used: through the last non-empty bucket plus
    /// three, so the tail stays visible without dragging in the whole 1 s axis.
    private var shown: [HistBucket] {
        var lastNonEmpty = 0
        for (i, b) in buckets.enumerated() where b.count > 0 { lastNonEmpty = i }
        return Array(buckets.prefix(min(buckets.count, lastNonEmpty + 3)))
    }

    var body: some View {
        // The bucket edge doubles as the category label — a band scale keeps
        // the bars a sensible width whatever the (non-uniform) bucket spacing.
        let shown = shown
        let labels = shown.map { "\($0.ms)" }
        let labelEvery = max(1, Int((Double(shown.count) / 14).rounded(.up)))
        let ticks = labels.enumerated().filter { $0.offset % labelEvery == 0 }.map(\.element)

        Chart {
            ForEach(Array(shown.enumerated()), id: \.offset) { i, b in
                BarMark(x: .value("bucket", labels[i]), y: .value("frames", b.count),
                        width: .ratio(0.86))
                    .foregroundStyle(FS.cBar.opacity(0.45))
                    .cornerRadius(2)
            }
        }
        .chartXScale(domain: labels)
        .chartXAxis {
            AxisMarks(values: ticks) { value in
                if let ms = value.as(String.self) {
                    AxisValueLabel {
                        Text("\(ms)ms")
                            .font(FS.mono(9))
                            .foregroundStyle(FS.muted)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(FS.grid)
                if let v = value.as(Int.self) {
                    AxisValueLabel {
                        Text("\(v)").font(FS.mono(10)).foregroundStyle(FS.muted)
                    }
                }
            }
        }
    }
}

// MARK: - helpers

private func xRange(_ points: [ChartPoint]) -> ClosedRange<Double> {
    guard let first = points.first?.t, let last = points.last?.t, last > first else {
        return 0...max(points.last?.t ?? 1, 1)
    }
    return first...last
}

/// The colour-swatch legend in each chart header.
struct ChartLegend: View {
    let items: [(String, Color)]

    var body: some View {
        HStack(spacing: 14) {
            ForEach(items, id: \.0) { label, color in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(color)
                        .frame(width: 8, height: 3)
                    Text(label)
                        .font(FS.mono(11))
                        .foregroundStyle(FS.muted)
                }
            }
        }
    }
}

/// A titled chart card: heading, optional legend, optional trailing subtitle.
struct ChartCard<Content: View>: View {
    let title: String
    var legend: [(String, Color)] = []
    var subtitle: String?
    var height: CGFloat = 194
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 13) {
                Text(title)
                    .font(FS.sans(14, .semibold))
                    .foregroundStyle(FS.text)
                if !legend.isEmpty { ChartLegend(items: legend) }
                if let subtitle {
                    Spacer(minLength: 8)
                    Text(subtitle)
                        .font(FS.mono(11))
                        .foregroundStyle(FS.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            content
                .frame(height: height)
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fsCard()
    }
}
