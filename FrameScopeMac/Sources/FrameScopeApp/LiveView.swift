//! The centre column: the FPS hero, the jank chips, the layer line and the
//! three charts.

import FrameKit
import SwiftUI

struct LiveView: View {
    let model: AppModel

    private var frame: FrameMetrics? { model.lastSample?.frame }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                hero
                chips
                layerBar

                ChartCard(title: "Frame rate",
                          legend: [("avg", FS.cAvg), ("P90", FS.cP90), ("1% low", FS.cP99)]) {
                    FPSChart(points: model.points)
                }

                ChartCard(title: "System",
                          legend: [("CPU %", FS.cCPU), ("GPU %", FS.cGPU), ("Temp °C", FS.cTemp)],
                          subtitle: Fmt.systemLine(model.lastSample)) {
                    SystemChart(points: model.points)
                }

                ChartCard(title: "Frame-time distribution",
                          subtitle: "present-to-present, current window",
                          height: 172) {
                    HistogramChart(buckets: model.histogram)
                }
            }
            .padding(.trailing, 2)
        }
        .scrollIndicators(.automatic)
    }

    // MARK: - hero

    private var hero: some View {
        HStack(alignment: .bottom, spacing: 24) {
            HStack(alignment: .firstTextBaseline, spacing: 11) {
                Text(Fmt.f(frame?.avgFps))
                    .font(FS.mono(60, .medium))
                    .foregroundStyle(FS.text)
                    .lineLimit(1)
                    .fixedSize()
                Text("FPS AVG")
                    .font(FS.sans(12))
                    .tracking(1.1)
                    .foregroundStyle(FS.muted)
                    .fixedSize()
                if let rate = Fmt.rate(frame) {
                    Text(rate)
                        .font(FS.mono(11))
                        .foregroundStyle(FS.muted)
                        .fixedSize()
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .overlay(Capsule().strokeBorder(FS.border, lineWidth: 1))
                }
            }
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 26) {
                substat("P50", frame.map { $0.fpsP50 > 0 ? Fmt.f($0.fpsP50) : Fmt.dash } ?? Fmt.dash)
                substat("P90", Fmt.f(frame?.fpsP90))
                substat("1% Low (P99)", Fmt.f(frame?.fpsP99))
                substat("Var(FPS)", Fmt.f(model.fpsStdDev))
            }
            .padding(.bottom, 7)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fsCard()
    }

    private func substat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(FS.sans(11))
                .foregroundStyle(FS.muted)
            Text(value)
                .font(FS.mono(22, .medium))
                .foregroundStyle(FS.text)
        }
        .lineLimit(1)
        .fixedSize()
    }

    // MARK: - chips

    private var chips: some View {
        HStack(spacing: 12) {
            chip("Janky %", frame.map { $0.timelineTotal > 0 ? Fmt.pct($0.jankyPct) : Fmt.dash }
                    ?? Fmt.dash)
            chip("Jank >84ms", Fmt.int(frame?.jankCount))
            chip("BigJank >125ms", Fmt.int(frame?.bigJankCount))
            chip("Stutter %", frame.map { Fmt.pct($0.stutterPct) } ?? Fmt.dash)
            chip("Dropped", Fmt.int(frame?.droppedFrames))
        }
    }

    private func chip(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(label)
                .font(FS.sans(11))
                .foregroundStyle(FS.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(value)
                .font(FS.mono(21, .medium))
                .foregroundStyle(FS.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fsCard(FS.surface, radius: FS.radiusSm)
    }

    // MARK: - layer line

    private var layerBar: some View {
        Text(model.layerLine)
            .font(FS.mono(11.5))
            .foregroundStyle(FS.muted)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fsCard(FS.surface2, radius: FS.radiusSm)
    }
}
