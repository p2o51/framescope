//! Number and label formatting for the tiles, mirroring `updateTiles()` in
//! `src/main.ts` (including its em-dash placeholders).

import FrameKit
import Foundation

enum Fmt {
    static let dash = "—"

    static func f(_ v: Double?, _ digits: Int = 1) -> String {
        guard let v, v.isFinite else { return dash }
        return String(format: "%.\(digits)f", v)
    }

    static func pct(_ v: Double?, _ digits: Int = 1) -> String {
        guard let v, v.isFinite else { return dash }
        return String(format: "%.\(digits)f%%", v)
    }

    static func int(_ v: UInt64?) -> String {
        v.map(String.init) ?? dash
    }

    /// "60 Hz", or "60 / 120 Hz" when the render and panel rates differ.
    static func rate(_ m: FrameMetrics?) -> String? {
        guard let m, let hz = m.effectiveHz else { return nil }
        if let d = m.displayRefreshHz, let r = m.renderHz, d != r {
            return String(format: "%.0f / %.0f Hz", r, d)
        }
        return String(format: "%.0f Hz", hz)
    }

    /// The dense system read-out on the right of the "System" chart header.
    static func systemLine(_ s: Sample?) -> String {
        guard let s else { return "CPU · temp · power" }
        var bits: [String] = []
        if let v = s.cpuPct { bits.append("CPU \(String(format: "%.0f", v))%") }
        if let v = s.cpuFreqMhz { bits.append("\(String(format: "%.2f", v / 1000))GHz") }
        if let v = s.gpuPct {
            bits.append("GPU \(String(format: "%.0f", v))%")
        } else if let v = s.gpuFreqMhz {
            bits.append("GPU \(String(format: "%.0f", v))MHz")
        }
        if let v = s.memPssMb { bits.append("Mem \(String(format: "%.0f", v))MB") }
        if let v = s.tempC { bits.append("Temp \(String(format: "%.1f", v))°C") }
        if let v = s.battTempC { bits.append("Batt \(String(format: "%.1f", v))°C") }
        if let v = s.powerMw { bits.append("Pwr \(String(format: "%.0f", v))mW") }
        if s.netRxKbps != nil || s.netTxKbps != nil {
            bits.append("Net ↓\(String(format: "%.0f", s.netRxKbps ?? 0)) "
                        + "↑\(String(format: "%.0f", s.netTxKbps ?? 0))KB/s")
        }
        return bits.isEmpty ? "no system data" : bits.joined(separator: "  ·  ")
    }

    /// "7/20/26, 11:24:05 PM" — the locale-aware stamp on session cards.
    static func date(_ epochSeconds: Int64) -> String {
        let df = DateFormatter()
        df.dateStyle = .short
        df.timeStyle = .medium
        return df.string(from: Date(timeIntervalSince1970: Double(epochSeconds)))
    }

    static func interval(_ ms: UInt64) -> String {
        ms % 1000 == 0 ? "\(ms / 1000) s" : String(format: "%.1f s", Double(ms) / 1000)
    }
}
