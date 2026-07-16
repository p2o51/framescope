//! SQLite persistence for recorded sessions and their per-window samples.
//! Each sample stores flat columns (for CSV export and summaries) plus the
//! full `Sample` JSON (for lossless reload, including the histogram).

use crate::model::{Sample, SessionMeta, StartConfig};
use rusqlite::{params, Connection};
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

pub fn now_secs() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

pub fn open(db_path: &Path) -> Result<Connection, String> {
    let conn = Connection::open(db_path).map_err(|e| e.to_string())?;
    conn.pragma_update(None, "journal_mode", "WAL")
        .map_err(|e| e.to_string())?;
    conn.busy_timeout(std::time::Duration::from_secs(5))
        .map_err(|e| e.to_string())?;
    Ok(conn)
}

pub fn init_db(db_path: &PathBuf) -> Result<(), String> {
    let conn = open(db_path)?;
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS sessions (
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
         CREATE INDEX IF NOT EXISTS idx_samples_session ON samples(session_id);",
    )
    .map_err(|e| e.to_string())?;

    // v2 columns — ALTER in place so existing databases upgrade. Only the
    // benign "duplicate column name" error is ignored; anything else (locked
    // DB, I/O error) must propagate, otherwise every subsequent insert fails
    // silently and the session records nothing.
    for col in [
        "cpu_freq_mhz REAL",
        "cpu_norm REAL",
        "gpu_pct REAL",
        "gpu_freq_mhz REAL",
        "batt_temp REAL",
        "batt_level REAL",
        "net_rx REAL",
        "net_tx REAL",
    ] {
        if let Err(e) = conn.execute(&format!("ALTER TABLE samples ADD COLUMN {col}"), []) {
            let msg = e.to_string();
            if !msg.contains("duplicate column name") {
                return Err(msg);
            }
        }
    }
    Ok(())
}

pub fn create_session(conn: &Connection, config: &StartConfig, name: &str) -> Result<i64, String> {
    conn.execute(
        "INSERT INTO sessions (name, device, package, layer_mode, started_at, interval_ms)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
        params![
            name,
            config.serial,
            config.package,
            config.layer_mode,
            now_secs(),
            config.interval_ms as i64,
        ],
    )
    .map_err(|e| e.to_string())?;
    Ok(conn.last_insert_rowid())
}

pub fn insert_sample(conn: &Connection, session_id: i64, s: &Sample) -> Result<(), String> {
    let f = s.frame.as_ref();
    let json = serde_json::to_string(s).map_err(|e| e.to_string())?;
    conn.execute(
        "INSERT INTO samples
           (session_id, t_ms, avg_fps, fps_p90, fps_p99, jank, big_jank, stutter,
            janky_pct, dropped, cpu, mem, temp, current_ma, voltage, power,
            cpu_freq_mhz, cpu_norm, gpu_pct, gpu_freq_mhz, batt_temp, batt_level,
            net_rx, net_tx, json)
         VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15,?16,
                 ?17,?18,?19,?20,?21,?22,?23,?24,?25)",
        params![
            session_id,
            s.t_ms as i64,
            f.map(|x| x.avg_fps),
            f.map(|x| x.fps_p90),
            f.map(|x| x.fps_p99),
            f.map(|x| x.jank_count as i64),
            f.map(|x| x.big_jank_count as i64),
            f.map(|x| x.stutter_pct),
            f.map(|x| x.janky_pct),
            f.map(|x| x.dropped_frames as i64),
            s.cpu_pct,
            s.mem_pss_mb,
            s.temp_c,
            s.current_ma,
            s.voltage_v,
            s.power_mw,
            s.cpu_freq_mhz,
            s.cpu_norm_pct,
            s.gpu_pct,
            s.gpu_freq_mhz,
            s.batt_temp_c,
            s.batt_level,
            s.net_rx_kbps,
            s.net_tx_kbps,
            json,
        ],
    )
    .map_err(|e| e.to_string())?;
    Ok(())
}

pub fn finalize_session(conn: &Connection, session_id: i64) -> Result<(), String> {
    conn.execute(
        "UPDATE sessions SET ended_at = ?1 WHERE id = ?2",
        params![now_secs(), session_id],
    )
    .map_err(|e| e.to_string())?;
    Ok(())
}

pub fn list_sessions(conn: &Connection) -> Result<Vec<SessionMeta>, String> {
    let mut stmt = conn
        .prepare(
            "SELECT s.id, s.name, s.device, s.package, s.layer_mode, s.started_at,
                    s.ended_at, s.interval_ms,
                    (SELECT COUNT(*) FROM samples x WHERE x.session_id = s.id),
                    (SELECT AVG(avg_fps) FROM samples x
                        WHERE x.session_id = s.id AND x.avg_fps IS NOT NULL)
             FROM sessions s ORDER BY s.id DESC",
        )
        .map_err(|e| e.to_string())?;
    let rows = stmt
        .query_map([], |r| {
            Ok(SessionMeta {
                id: r.get(0)?,
                name: r.get(1)?,
                device: r.get(2)?,
                package: r.get(3)?,
                layer_mode: r.get(4)?,
                started_at: r.get(5)?,
                ended_at: r.get(6)?,
                interval_ms: r.get(7)?,
                sample_count: r.get(8)?,
                avg_fps: r.get(9)?,
            })
        })
        .map_err(|e| e.to_string())?;
    let mut out = Vec::new();
    for r in rows {
        out.push(r.map_err(|e| e.to_string())?);
    }
    Ok(out)
}

pub fn session_samples(conn: &Connection, id: i64) -> Result<Vec<Sample>, String> {
    let mut stmt = conn
        .prepare("SELECT json FROM samples WHERE session_id = ?1 ORDER BY t_ms ASC")
        .map_err(|e| e.to_string())?;
    let rows = stmt
        .query_map(params![id], |r| r.get::<_, String>(0))
        .map_err(|e| e.to_string())?;
    let mut out = Vec::new();
    for r in rows {
        let json = r.map_err(|e| e.to_string())?;
        if let Ok(s) = serde_json::from_str::<Sample>(&json) {
            out.push(s);
        }
    }
    Ok(out)
}

pub fn delete_session(conn: &Connection, id: i64) -> Result<(), String> {
    conn.execute("DELETE FROM samples WHERE session_id = ?1", params![id])
        .map_err(|e| e.to_string())?;
    conn.execute("DELETE FROM sessions WHERE id = ?1", params![id])
        .map_err(|e| e.to_string())?;
    Ok(())
}

pub fn export_csv(conn: &Connection, id: i64, path: &str) -> Result<(), String> {
    let mut stmt = conn
        .prepare(
            "SELECT t_ms, avg_fps, fps_p90, fps_p99, jank, big_jank, stutter, janky_pct,
                    dropped, cpu, mem, temp, current_ma, voltage, power,
                    cpu_freq_mhz, cpu_norm, gpu_pct, gpu_freq_mhz, batt_temp,
                    batt_level, net_rx, net_tx
             FROM samples WHERE session_id = ?1 ORDER BY t_ms ASC",
        )
        .map_err(|e| e.to_string())?;

    let mut csv = String::from(
        "t_ms,avg_fps,fps_p90,fps_p99,jank,big_jank,stutter_pct,janky_pct,dropped,cpu_pct,mem_pss_mb,temp_c,current_ma,voltage_v,power_mw,cpu_freq_mhz,cpu_norm_pct,gpu_pct,gpu_freq_mhz,batt_temp_c,batt_level,net_rx_kbps,net_tx_kbps\n",
    );
    let mut rows = stmt.query(params![id]).map_err(|e| e.to_string())?;
    while let Some(r) = rows.next().map_err(|e| e.to_string())? {
        let cell_i = |i: usize| -> String {
            r.get::<_, Option<i64>>(i)
                .ok()
                .flatten()
                .map(|v| v.to_string())
                .unwrap_or_default()
        };
        let cell_f = |i: usize| -> String {
            r.get::<_, Option<f64>>(i)
                .ok()
                .flatten()
                .map(|v| format!("{v:.3}"))
                .unwrap_or_default()
        };
        let mut line = format!(
            "{},{},{},{},{},{},{},{},{}",
            cell_i(0),
            cell_f(1),
            cell_f(2),
            cell_f(3),
            cell_i(4),
            cell_i(5),
            cell_f(6),
            cell_f(7),
            cell_i(8),
        );
        for i in 9..=22 {
            line.push(',');
            line.push_str(&cell_f(i));
        }
        line.push('\n');
        csv.push_str(&line);
    }
    std::fs::write(path, csv).map_err(|e| e.to_string())?;
    Ok(())
}
