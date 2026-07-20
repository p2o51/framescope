//! Non-root extended device metrics collected over adb: process CPU%, memory
//! PSS, thermal, and battery current/voltage. Everything degrades gracefully
//! to `nil` when a source is unavailable (e.g. an emulator with no battery).
//! Port of `src-tauri/src/metrics.rs`.

import Foundation

/// Carries previous cumulative readings (CPU jiffies, network byte counters)
/// so we can compute deltas each tick.
public final class CpuState {
    var procPrev: UInt64?
    var totalPrev: UInt64?
    var netRxPrev: UInt64?
    var netTxPrev: UInt64?
    var netTPrev: UInt64?   // monotonic nanoseconds

    public init() {}
}

public struct SystemSample: Sendable {
    public var cpuPct: Double?
    public var memPssMb: Double?
    public var tempC: Double?
    public var currentMa: Double?
    public var voltageV: Double?
    public var powerMw: Double?
    public var cpuFreqMhz: Double?
    public var cpuNormPct: Double?
    public var gpuPct: Double?
    public var gpuFreqMhz: Double?
    public var battTempC: Double?
    public var battLevel: Double?
    public var netRxKbps: Double?
    public var netTxKbps: Double?

    public init() {}
}

public enum SystemMetrics {

    /// Collect the enabled extended metrics for `package` on `serial`.
    public static func collect(serial: String,
                               package: String,
                               toggles: MetricToggles,
                               state: CpuState) -> SystemSample {
        var s = SystemSample()

        // CPU, GPU, battery and network counters share a single adb round-trip.
        if toggles.cpu || toggles.power || toggles.net {
            if let out = try? ADB.shell(serial, combinedCmd(package)) {
                let parsed = parseCombined(out)
                if toggles.cpu {
                    s.cpuPct = computeCPU(state, parsed.procJiffies, parsed.totalJiffies)
                    if let (cur, max) = weightedFreq(parsed.freqs) {
                        s.cpuFreqMhz = cur / 1000.0   // kHz -> MHz
                        if let pct = s.cpuPct, max > 0 {
                            s.cpuNormPct = pct * (cur / max)
                        }
                    }
                    s.gpuPct = parsed.gpuBusyPct
                    s.gpuFreqMhz = parsed.gpuFreqHz.map { $0 / 1_000_000.0 }
                }
                if toggles.power {
                    s.currentMa = parsed.currentUa.map { Double($0) / 1000.0 }
                    s.voltageV = parsed.voltageUv.map { Double($0) / 1_000_000.0 }
                    if let i = s.currentMa, let v = s.voltageV {
                        s.powerMw = abs(i) * v
                    }
                    s.battTempC = parsed.battTempDeci.map { Double($0) / 10.0 }
                    s.battLevel = parsed.battLevel.map(Double.init)
                }
                if toggles.net {
                    let (rx, tx) = computeNet(state, parsed.netRx, parsed.netTx)
                    s.netRxKbps = rx
                    s.netTxKbps = tx
                }
            }
        }

        if toggles.mem { s.memPssMb = collectMemPSS(serial: serial, package: package) }
        if toggles.temp { s.tempC = collectTemperature(serial: serial) }

        return s
    }

    // MARK: - the one-shot device probe

    /// Emit key=value lines that are cheap to parse. Everything below is a
    /// single adb round-trip: process + aggregate jiffies, battery, per-cluster
    /// cpufreq, GPU busy/clock (multi-vendor probes), and /proc/net/dev.
    static func combinedCmd(_ package: String) -> String {
        #"pid=$(pidof "# + package + #" 2>/dev/null | tr ' ' '\n' | head -1); "#
        + #"echo "PID=$pid"; "#
        + #"if [ -n "$pid" ]; then echo "STAT=$(cat /proc/$pid/stat 2>/dev/null)"; fi; "#
        + #"echo "AGG=$(head -1 /proc/stat)"; "#
        + #"echo "CUR=$(cat /sys/class/power_supply/battery/current_now 2>/dev/null)"; "#
        + #"echo "VOL=$(cat /sys/class/power_supply/battery/voltage_now 2>/dev/null)"; "#
        + #"echo "BTMP=$(cat /sys/class/power_supply/battery/temp 2>/dev/null)"; "#
        + #"echo "BLVL=$(cat /sys/class/power_supply/battery/capacity 2>/dev/null)"; "#
        + #"for p in /sys/devices/system/cpu/cpufreq/policy*; do "#
        + #"[ -d "$p" ] && echo "FRQ=$(cat $p/scaling_cur_freq 2>/dev/null):$(cat $p/cpuinfo_max_freq 2>/dev/null):$(cat $p/related_cpus 2>/dev/null | wc -w)"; "#
        + #"done; "#
        + #"echo "GPUP=$(cat /sys/class/kgsl/kgsl-3d0/gpu_busy_percentage 2>/dev/null)"; "#
        + #"echo "GPUB=$(cat /sys/kernel/gpu/gpu_busy 2>/dev/null)"; "#
        + #"echo "GPUR=$(cat /sys/class/kgsl/kgsl-3d0/gpubusy 2>/dev/null)"; "#
        + #"echo "GPUF=$(for f in /sys/class/kgsl/kgsl-3d0/gpuclk /sys/class/devfreq/*gpu*/cur_freq /sys/class/devfreq/*g3d*/cur_freq; do v=$(cat "$f" 2>/dev/null); if [ -n "$v" ]; then echo "$v"; break; fi; done)"; "#
        + #"sed 's/^/NET=/' /proc/net/dev 2>/dev/null"#
    }

    public struct Combined {
        public var procJiffies: UInt64?
        public var totalJiffies: UInt64?
        public var currentUa: Int64?
        public var voltageUv: Int64?
        public var battTempDeci: Int64?
        public var battLevel: Int64?
        /// Per cpufreq policy: (curKHz, maxKHz, coreCount).
        public var freqs: [(Double, Double, UInt32)] = []
        public var gpuBusyPct: Double?
        public var gpuFreqHz: Double?
        public var netRx: UInt64?
        public var netTx: UInt64?
    }

    /// Interfaces that carry real app traffic (wifi/cellular/emulator ethernet).
    /// Qualcomm exposes cellular bytes on BOTH the muxed rmnet_data* netdevs and
    /// the underlying aggregation device (rmnet_ipa/mhi/usb); counting both
    /// would double the throughput, so the physical aggregators are excluded.
    public static func isTrafficIface(_ name: String) -> Bool {
        for p in ["rmnet_ipa", "rmnet_mhi", "rmnet_usb"] where name.hasPrefix(p) {
            return false
        }
        return ["wlan", "rmnet", "ccmni", "eth", "radio", "seth"]
            .contains { name.hasPrefix($0) }
    }

    public static func parseCombined(_ out: String) -> Combined {
        var c = Combined()
        var netRx: UInt64 = 0
        var netTx: UInt64 = 0
        var netSeen = false

        for raw in out.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let stat = line.after("STAT=") {
                c.procJiffies = procJiffiesFromStat(stat)
            } else if let agg = line.after("AGG=") {
                c.totalJiffies = totalJiffiesFromAgg(agg)
            } else if let cur = line.after("CUR=") {
                c.currentUa = Int64(cur.trimmed)
            } else if let vol = line.after("VOL=") {
                c.voltageUv = Int64(vol.trimmed)
            } else if let v = line.after("BTMP=") {
                c.battTempDeci = Int64(v.trimmed)
            } else if let v = line.after("BLVL=") {
                c.battLevel = Int64(v.trimmed)
            } else if let v = line.after("FRQ=") {
                let parts = v.trimmed.split(separator: ":", omittingEmptySubsequences: false)
                if parts.count == 3,
                   let cur = Double(parts[0]), let max = Double(parts[1]),
                   let n = UInt32(parts[2]),
                   cur > 0, max > 0, n > 0 {
                    c.freqs.append((cur, max, n))
                }
            } else if let v = line.after("GPUP=") {
                if c.gpuBusyPct == nil { c.gpuBusyPct = parsePct(v) }
            } else if let v = line.after("GPUB=") {
                if c.gpuBusyPct == nil { c.gpuBusyPct = parsePct(v) }
            } else if let v = line.after("GPUR=") {
                // Adreno `gpubusy`: "<busy> <total>" cycle counters for the
                // window. "0 0" is a valid reading (GPU power-collapsed)
                // meaning 0% busy.
                if c.gpuBusyPct == nil {
                    let nums = v.split(whereSeparator: \.isWhitespace).compactMap { Double($0) }
                    if nums.count == 2 {
                        if nums[1] > 0 {
                            c.gpuBusyPct = min(max(nums[0] / nums[1] * 100.0, 0), 100)
                        } else if nums[0] == 0 {
                            c.gpuBusyPct = 0
                        }
                    }
                }
            } else if let v = line.after("GPUF=") {
                c.gpuFreqHz = Double(v.trimmed).flatMap { $0 > 0 ? $0 : nil }
            } else if let v = line.after("NET=") {
                // /proc/net/dev data line: "iface: rx_bytes … (8 cols) tx_bytes …"
                let t = v.trimmed
                guard let colon = t.firstIndex(of: ":") else { continue }
                let iface = String(t[t.startIndex..<colon]).trimmed
                guard isTrafficIface(iface) else { continue }
                let cols = t[t.index(after: colon)...]
                    .split(whereSeparator: \.isWhitespace)
                    .compactMap { UInt64($0) }
                if cols.count >= 9 {
                    netRx += cols[0]
                    netTx += cols[8]
                    netSeen = true
                }
            }
        }

        if netSeen {
            c.netRx = netRx
            c.netTx = netTx
        }
        return c
    }

    /// "57", "57 %", "57%", " 57" -> 57.0
    public static func parsePct(_ s: String) -> Double? {
        let cleaned = s.drop(while: \.isWhitespace)
            .prefix { ($0.isASCII && $0.isNumber) || $0 == "." }
        guard let v = Double(cleaned), (0...100).contains(v) else { return nil }
        return v
    }

    /// Core-count-weighted mean of (cur, max) frequencies in kHz.
    public static func weightedFreq(_ freqs: [(Double, Double, UInt32)]) -> (Double, Double)? {
        if freqs.isEmpty { return nil }
        let total = freqs.reduce(0.0) { $0 + Double($1.2) }
        if total == 0 { return nil }
        let cur = freqs.reduce(0.0) { $0 + $1.0 * Double($1.2) } / total
        let max = freqs.reduce(0.0) { $0 + $1.1 * Double($1.2) } / total
        return (cur, max)
    }

    /// Diff cumulative interface byte counters into KB/s for this window.
    public static func computeNet(_ state: CpuState,
                           _ rxNow: UInt64?,
                           _ txNow: UInt64?) -> (Double?, Double?) {
        let now = DispatchTime.now().uptimeNanoseconds
        guard let rx = rxNow, let tx = txNow else { return (nil, nil) }
        var result: (Double?, Double?) = (nil, nil)
        if let rp = state.netRxPrev, let tp = state.netTxPrev, let t0 = state.netTPrev {
            let dt = Double(now &- t0) / 1_000_000_000.0
            if dt > 0.05 {
                // Counters reset when an interface goes down: saturate at 0.
                result = (Double(rx.saturatingSub(rp)) / dt / 1024.0,
                          Double(tx.saturatingSub(tp)) / dt / 1024.0)
            }
        }
        // else: first tick establishes the baseline
        state.netRxPrev = rx
        state.netTxPrev = tx
        state.netTPrev = now
        return result
    }

    /// utime (field 14) + stime (field 15) from /proc/<pid>/stat. The comm
    /// field (2) may contain spaces/parens, so we split after the final ')'.
    public static func procJiffiesFromStat(_ stat: String) -> UInt64? {
        guard let lastParen = stat.lastIndex(of: ")") else { return nil }
        let after = stat[stat.index(after: lastParen)...]
        let toks = after.split(whereSeparator: \.isWhitespace)
        // after ')' the tokens start at field 3 (state); utime is field 14 -> idx 11
        guard toks.count > 12,
              let utime = UInt64(toks[11]), let stime = UInt64(toks[12]) else { return nil }
        return utime + stime
    }

    /// Sum of all numeric fields on the aggregate `cpu` line of /proc/stat.
    static func totalJiffiesFromAgg(_ agg: String) -> UInt64? {
        var it = agg.split(whereSeparator: \.isWhitespace).makeIterator()
        guard let head = it.next(), head.hasPrefix("cpu") else { return nil }
        var sum: UInt64 = 0
        while let t = it.next() {
            if let v = UInt64(t) { sum += v }
        }
        return sum == 0 ? nil : sum
    }

    public static func computeCPU(_ state: CpuState,
                           _ procNow: UInt64?,
                           _ totalNow: UInt64?) -> Double? {
        guard let p = procNow, let t = totalNow else { return nil }
        var result: Double?
        if let pp = state.procPrev, let tp = state.totalPrev, t > tp {
            let procDelta = Double(p.saturatingSub(pp))
            let totalDelta = Double(t - tp)
            // total_jiffies aggregates all cores; scale to a single-core basis.
            result = max(procDelta / totalDelta * 100.0, 0)
        }
        // else: first tick establishes a baseline
        state.procPrev = p
        state.totalPrev = t
        return result
    }

    static func collectMemPSS(serial: String, package: String) -> Double? {
        guard let out = try? ADB.shell(serial, "dumpsys meminfo \(package)") else { return nil }
        let lines = out.split(separator: "\n", omittingEmptySubsequences: false)
        // Newer format: "TOTAL PSS:   152340   …"
        for raw in lines {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if let r = t.range(of: "TOTAL PSS:"),
               let kb = firstUInt(String(t[r.upperBound...])) {
                return Double(kb) / 1024.0
            }
        }
        // Older format: a line beginning with "TOTAL" then the PSS total.
        for raw in lines {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("TOTAL ") || t == "TOTAL" {
                if let kb = firstUInt(String(t.dropFirst(min(5, t.count)))) {
                    return Double(kb) / 1024.0
                }
            }
        }
        return nil
    }

    static func collectTemperature(serial: String) -> Double? {
        guard let out = try? ADB.shell(serial, "dumpsys thermalservice") else { return nil }
        return parseThermal(out)
    }

    /// Prefer TYPE_CPU sensors (`mType=0` — named LITTLE/MID/BIG on Tensor),
    /// then CPU-ish names, then the hottest plausible sensor.
    public static func parseThermal(_ out: String) -> Double? {
        var typeCPU: Double?
        var namedCPU: Double?
        var maxTemp: Double?
        for line in out.split(separator: "\n", omittingEmptySubsequences: false) {
            let s = String(line)
            guard let raw = extractAfter(s, "mValue="), let val = Double(raw),
                  val > 0, val < 150 else { continue }
            maxTemp = maxTemp.map { Swift.max($0, val) } ?? val
            if extractAfter(s, "mType=") == "0" {
                typeCPU = typeCPU.map { Swift.max($0, val) } ?? val
            }
            let upper = s.uppercased()
            if upper.contains("CPU") || upper.contains("LITTLE") || upper.contains("BIG") {
                namedCPU = namedCPU.map { Swift.max($0, val) } ?? val
            }
        }
        return typeCPU ?? namedCPU ?? maxTemp
    }

    // MARK: - tiny scanning helpers

    static func firstUInt(_ s: String) -> UInt64? {
        var digits = ""
        for c in s {
            if c.isASCII && c.isNumber {
                digits.append(c)
            } else if !digits.isEmpty {
                break
            }
        }
        return UInt64(digits)
    }

    /// Return the token following `needle`, stopping at the next `,`, `}` or
    /// whitespace.
    static func extractAfter(_ line: String, _ needle: String) -> String? {
        guard let r = line.range(of: needle) else { return nil }
        let rest = line[r.upperBound...]
        let end = rest.firstIndex { $0 == "," || $0 == "}" || $0.isWhitespace } ?? rest.endIndex
        return String(rest[rest.startIndex..<end])
    }
}

private extension String {
    /// The remainder after a literal prefix, or nil when the prefix is absent.
    func after(_ prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}

private extension UInt64 {
    /// `self - other`, clamped at zero — Rust's `saturating_sub`.
    func saturatingSub(_ other: UInt64) -> UInt64 { self > other ? self - other : 0 }
}
