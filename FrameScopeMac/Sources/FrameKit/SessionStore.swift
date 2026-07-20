//! SQLite persistence for recorded sessions and their per-window samples.
//! Each sample stores flat columns (for CSV export and summaries) plus the
//! full `Sample` JSON (for lossless reload, including the histogram).
//! Port of `src-tauri/src/session.rs`.
//!
//! The database lives at the same path the Tauri build uses, so sessions
//! recorded by either binary show up in both.

import Foundation

public final class SessionStore: @unchecked Sendable {

    /// `~/Library/Application Support/app.framescope.desktop/framescope.db`
    public static func defaultDatabaseURL() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory,
                                               in: .userDomainMask,
                                               appropriateFor: nil,
                                               create: true)
        let bundleID = Bundle.main.bundleIdentifier ?? "app.framescope.desktop"
        // Running from `swift run` there is no bundle id of our own; fall back
        // to the shipping one so dev runs and the .app share a database.
        let dir = base.appendingPathComponent(
            bundleID.hasPrefix("app.framescope") ? bundleID : "app.framescope.desktop",
            isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("framescope.db")
    }

    public static let shared: SessionStore = {
        do {
            return try SessionStore(url: try defaultDatabaseURL())
        } catch {
            fatalError("FrameScope: could not open the session database: \(error)")
        }
    }()

    private let conn: SQLiteConnection
    private let lock = NSLock()
    public let url: URL

    public init(url: URL) throws {
        self.url = url
        self.conn = try SQLiteConnection(path: url.path)
        try initSchema()
    }

    public static func nowSecs() -> Int64 { Int64(Date().timeIntervalSince1970) }

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    // MARK: - schema

    private func initSchema() throws {
        try withLock {
            try conn.exec("""
                CREATE TABLE IF NOT EXISTS sessions (
                    id          INTEGER PRIMARY KEY AUTOINCREMENT,
                    name        TEXT NOT NULL,
                    device      TEXT NOT NULL,
                    package     TEXT NOT NULL,
                    layer_mode  TEXT NOT NULL,
                    started_at  INTEGER NOT NULL,
                    ended_at    INTEGER,
                    interval_ms INTEGER NOT NULL
                 );
                 CREATE TABLE IF NOT EXISTS samples (
                    session_id  INTEGER NOT NULL,
                    t_ms        INTEGER NOT NULL,
                    avg_fps     REAL,
                    fps_p90     REAL,
                    fps_p99     REAL,
                    jank        INTEGER,
                    big_jank    INTEGER,
                    stutter     REAL,
                    janky_pct   REAL,
                    dropped     INTEGER,
                    cpu         REAL,
                    mem         REAL,
                    temp        REAL,
                    current_ma  REAL,
                    voltage     REAL,
                    power       REAL,
                    json        TEXT NOT NULL,
                    FOREIGN KEY(session_id) REFERENCES sessions(id)
                 );
                 CREATE INDEX IF NOT EXISTS idx_samples_session ON samples(session_id);
                """)

            // v2 columns — ALTER in place so existing databases upgrade. Only
            // the benign "duplicate column name" error is ignored; anything
            // else (locked DB, I/O error) must propagate, otherwise every
            // subsequent insert fails silently and the session records nothing.
            for col in ["cpu_freq_mhz REAL", "cpu_norm REAL", "gpu_pct REAL",
                        "gpu_freq_mhz REAL", "batt_temp REAL", "batt_level REAL",
                        "net_rx REAL", "net_tx REAL"] {
                do {
                    try conn.exec("ALTER TABLE samples ADD COLUMN \(col)")
                } catch let e as FrameScopeError {
                    if !e.message.contains("duplicate column name") { throw e }
                }
            }
        }
    }

    // MARK: - writes

    public func createSession(config: StartConfig, name: String) throws -> Int64 {
        try withLock {
            try conn.run("""
                INSERT INTO sessions (name, device, package, layer_mode, started_at, interval_ms)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                """, [.text(name), .text(config.serial), .text(config.package),
                      .text(config.layerMode.rawValue), .int(Self.nowSecs()),
                      .int(Int64(config.intervalMs))])
            return conn.lastInsertRowID
        }
    }

    public func insert(sample s: Sample, sessionID: Int64) throws {
        let f = s.frame
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let json = String(decoding: try encoder.encode(s), as: UTF8.self)

        try withLock {
            try conn.run("""
                INSERT INTO samples
                  (session_id, t_ms, avg_fps, fps_p90, fps_p99, jank, big_jank, stutter,
                   janky_pct, dropped, cpu, mem, temp, current_ma, voltage, power,
                   cpu_freq_mhz, cpu_norm, gpu_pct, gpu_freq_mhz, batt_temp, batt_level,
                   net_rx, net_tx, json)
                VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15,?16,
                        ?17,?18,?19,?20,?21,?22,?23,?24,?25)
                """, [
                    .int(sessionID),
                    .int(Int64(s.tMs)),
                    .opt(f?.avgFps),
                    .opt(f?.fpsP90),
                    .opt(f?.fpsP99),
                    .opt(f.map { Int64($0.jankCount) }),
                    .opt(f.map { Int64($0.bigJankCount) }),
                    .opt(f?.stutterPct),
                    .opt(f?.jankyPct),
                    .opt(f.map { Int64($0.droppedFrames) }),
                    .opt(s.cpuPct),
                    .opt(s.memPssMb),
                    .opt(s.tempC),
                    .opt(s.currentMa),
                    .opt(s.voltageV),
                    .opt(s.powerMw),
                    .opt(s.cpuFreqMhz),
                    .opt(s.cpuNormPct),
                    .opt(s.gpuPct),
                    .opt(s.gpuFreqMhz),
                    .opt(s.battTempC),
                    .opt(s.battLevel),
                    .opt(s.netRxKbps),
                    .opt(s.netTxKbps),
                    .text(json),
                ])
        }
    }

    public func finalizeSession(_ sessionID: Int64) throws {
        try withLock {
            try conn.run("UPDATE sessions SET ended_at = ?1 WHERE id = ?2",
                         [.int(Self.nowSecs()), .int(sessionID)])
        }
    }

    public func deleteSession(_ id: Int64) throws {
        try withLock {
            try conn.run("DELETE FROM samples WHERE session_id = ?1", [.int(id)])
            try conn.run("DELETE FROM sessions WHERE id = ?1", [.int(id)])
        }
    }

    // MARK: - reads

    public func listSessions() throws -> [SessionMeta] {
        try withLock {
            try conn.query("""
                SELECT s.id, s.name, s.device, s.package, s.layer_mode, s.started_at,
                       s.ended_at, s.interval_ms,
                       (SELECT COUNT(*) FROM samples x WHERE x.session_id = s.id),
                       (SELECT AVG(avg_fps) FROM samples x
                           WHERE x.session_id = s.id AND x.avg_fps IS NOT NULL)
                FROM sessions s ORDER BY s.id DESC
                """) { r in
                SessionMeta(id: r.int(0),
                            name: r.text(1),
                            device: r.text(2),
                            package: r.text(3),
                            layerMode: r.text(4),
                            startedAt: r.int(5),
                            endedAt: r.optInt(6),
                            intervalMs: r.int(7),
                            sampleCount: r.int(8),
                            avgFps: r.optDouble(9))
            }
        }
    }

    public func samples(sessionID: Int64) throws -> [Sample] {
        let blobs: [String] = try withLock {
            try conn.query("SELECT json FROM samples WHERE session_id = ?1 ORDER BY t_ms ASC",
                           [.int(sessionID)]) { $0.text(0) }
        }
        let decoder = JSONDecoder()
        return blobs.compactMap { try? decoder.decode(Sample.self, from: Data($0.utf8)) }
    }

    // MARK: - CSV export

    public static let csvHeader =
        "t_ms,avg_fps,fps_p90,fps_p99,jank,big_jank,stutter_pct,janky_pct,dropped,"
        + "cpu_pct,mem_pss_mb,temp_c,current_ma,voltage_v,power_mw,cpu_freq_mhz,"
        + "cpu_norm_pct,gpu_pct,gpu_freq_mhz,batt_temp_c,batt_level,net_rx_kbps,net_tx_kbps\n"

    public func csv(sessionID: Int64) throws -> String {
        let rows: [String] = try withLock {
            try conn.query("""
                SELECT t_ms, avg_fps, fps_p90, fps_p99, jank, big_jank, stutter, janky_pct,
                       dropped, cpu, mem, temp, current_ma, voltage, power,
                       cpu_freq_mhz, cpu_norm, gpu_pct, gpu_freq_mhz, batt_temp,
                       batt_level, net_rx, net_tx
                FROM samples WHERE session_id = ?1 ORDER BY t_ms ASC
                """, [.int(sessionID)]) { r in
                let i = { (n: Int32) in r.optInt(n).map(String.init) ?? "" }
                let f = { (n: Int32) in r.optDouble(n).map { String(format: "%.3f", $0) } ?? "" }
                var cells = [i(0), f(1), f(2), f(3), i(4), i(5), f(6), f(7), i(8)]
                for n in Int32(9)...Int32(22) { cells.append(f(n)) }
                return cells.joined(separator: ",")
            }
        }
        return Self.csvHeader + rows.map { $0 + "\n" }.joined()
    }

    public func exportCSV(sessionID: Int64, to path: String) throws {
        try csv(sessionID: sessionID).write(toFile: path, atomically: true, encoding: .utf8)
    }
}
