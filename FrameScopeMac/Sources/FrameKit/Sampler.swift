//! Background capture thread: enables timestats, polls it on an interval with
//! windowed dump+clear, derives metrics, persists them, and streams each
//! `Sample` back to the UI. Port of `src-tauri/src/sampler.rs`.

import Foundation

public enum SamplerEvent: Sendable {
    case sample(Sample)
    case error(String)
    case ended(Int64)
}

public final class Sampler: @unchecked Sendable {

    private let stopFlag = Flag()
    private var thread: Thread?
    public let sessionID: Int64

    private let config: StartConfig
    private let store: SessionStore
    private let emit: @Sendable (SamplerEvent) -> Void

    public init(config: StartConfig,
                sessionID: Int64,
                store: SessionStore,
                emit: @escaping @Sendable (SamplerEvent) -> Void) {
        self.config = config
        self.sessionID = sessionID
        self.store = store
        self.emit = emit
    }

    /// Spawn the capture thread. The DB session row must already exist.
    public func start() {
        let t = Thread { [self] in runLoop() }
        t.name = "framescope.sampler"
        t.qualityOfService = .userInitiated
        thread = t
        t.start()
    }

    /// Signal the thread to stop. It finalizes the DB row and emits `.ended`.
    public func stop() {
        stopFlag.set()
    }

    public var isRunning: Bool { !(thread?.isFinished ?? true) }

    // MARK: - the loop

    private func runLoop() {
        let serial = config.serial
        let package = config.package
        let mode = config.layerMode
        let interval = Double(max(config.intervalMs, 200)) / 1000.0

        // Enable + clear timestats to start a fresh accounting window.
        do {
            _ = try ADB.shell(serial, "dumpsys SurfaceFlinger --timestats -enable -clear")
        } catch {
            emit(.error("could not enable timestats: \(error.localizedDescription)"))
            try? store.finalizeSession(sessionID)
            emit(.ended(sessionID))
            return
        }

        let start = Date()
        let cpuState = CpuState()

        // Prime the CPU/network baselines so the first reported tick has deltas.
        if config.metrics.cpu || config.metrics.net {
            _ = SystemMetrics.collect(serial: serial, package: package,
                                      toggles: config.metrics, state: cpuState)
        }

        while !stopFlag.isSet {
            let tickStart = Date()

            // Windowed sample: dump the accumulated stats, then clear for the next.
            let dump: String
            do {
                dump = try ADB.shell(serial, "dumpsys SurfaceFlinger --timestats -dump -clear")
            } catch {
                emit(.error("timestats dump failed: \(error.localizedDescription)"))
                break
            }

            let parsed = TimeStats.parse(dump)
            var frame: FrameMetrics?
            var layerName: String?
            if mode == .global {
                frame = TimeStats.metricsFromGlobal(parsed)
            } else if let l = TimeStats.selectLayer(parsed, package: package, mode: mode) {
                frame = TimeStats.metrics(from: l)
                layerName = l.layerName
            }

            let sys = SystemMetrics.collect(serial: serial, package: package,
                                            toggles: config.metrics, state: cpuState)

            var sample = Sample()
            sample.tMs = UInt64(max(0, Date().timeIntervalSince(start) * 1000))
            sample.layerName = layerName
            sample.frame = frame
            sample.cpuPct = sys.cpuPct
            sample.memPssMb = sys.memPssMb
            sample.tempC = sys.tempC
            sample.currentMa = sys.currentMa
            sample.voltageV = sys.voltageV
            sample.powerMw = sys.powerMw
            sample.cpuFreqMhz = sys.cpuFreqMhz
            sample.cpuNormPct = sys.cpuNormPct
            sample.gpuPct = sys.gpuPct
            sample.gpuFreqMhz = sys.gpuFreqMhz
            sample.battTempC = sys.battTempC
            sample.battLevel = sys.battLevel
            sample.netRxKbps = sys.netRxKbps
            sample.netTxKbps = sys.netTxKbps

            do {
                try store.insert(sample: sample, sessionID: sessionID)
            } catch {
                // Surface persistence failures immediately — otherwise the live
                // charts keep streaming while nothing is being recorded.
                FileHandle.standardError.write(Data(
                    "framescope: sample insert failed: \(error.localizedDescription)\n".utf8))
                emit(.error("sample not saved: \(error.localizedDescription)"))
                break
            }
            emit(.sample(sample))

            // Sleep the remainder of the interval, staying responsive to stop.
            let spent = Date().timeIntervalSince(tickStart)
            if spent < interval { sleepInterruptible(interval - spent) }
        }

        _ = try? ADB.shell(serial, "dumpsys SurfaceFlinger --timestats -disable")
        try? store.finalizeSession(sessionID)
        emit(.ended(sessionID))
    }

    private func sleepInterruptible(_ duration: TimeInterval) {
        let step = 0.05
        var left = duration
        while left > 0 {
            if stopFlag.isSet { return }
            let s = min(step, left)
            Thread.sleep(forTimeInterval: s)
            left -= s
        }
    }

    /// Tiny thread-safe boolean.
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false

        var isSet: Bool {
            lock.lock(); defer { lock.unlock() }
            return value
        }
        func set() {
            lock.lock(); value = true; lock.unlock()
        }
    }
}
