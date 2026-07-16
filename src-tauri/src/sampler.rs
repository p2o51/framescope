//! Background capture thread: enables timestats, polls it on an interval with
//! windowed dump+clear, derives metrics, persists them, and streams each
//! `Sample` to the UI via Tauri events.

use crate::metrics::{self, CpuState};
use crate::model::{Sample, StartConfig};
use crate::{adb, session, timestats};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};
use tauri::{AppHandle, Emitter};

pub struct SamplerControl {
    stop: Arc<AtomicBool>,
    handle: Option<JoinHandle<()>>,
    /// The session row this capture is writing to.
    #[allow(dead_code)]
    pub session_id: i64,
}

impl SamplerControl {
    /// Signal the thread to stop and wait for it to finish and finalize the DB.
    pub fn stop(&mut self) {
        self.stop.store(true, Ordering::Relaxed);
        if let Some(h) = self.handle.take() {
            let _ = h.join();
        }
    }
}

/// Spawn the capture thread. The DB session row must already exist.
pub fn spawn(
    app: AppHandle,
    db_path: PathBuf,
    config: StartConfig,
    session_id: i64,
) -> SamplerControl {
    let stop = Arc::new(AtomicBool::new(false));
    let stop_thread = stop.clone();

    let handle = thread::spawn(move || {
        run_loop(app, db_path, config, session_id, stop_thread);
    });

    SamplerControl {
        stop,
        handle: Some(handle),
        session_id,
    }
}

fn run_loop(
    app: AppHandle,
    db_path: PathBuf,
    config: StartConfig,
    session_id: i64,
    stop: Arc<AtomicBool>,
) {
    let serial = config.serial.clone();
    let package = config.package.clone();
    let mode = config.layer_mode.clone();
    let interval = Duration::from_millis(config.interval_ms.max(200));

    // A dedicated connection for this thread (WAL allows concurrent readers).
    let conn = match session::open(&db_path) {
        Ok(c) => c,
        Err(e) => {
            let _ = app.emit("capture-error", format!("db open failed: {e}"));
            return;
        }
    };

    // Enable + clear timestats to start a fresh accounting window.
    if let Err(e) = adb::shell(
        &serial,
        "dumpsys SurfaceFlinger --timestats -enable -clear",
    ) {
        let _ = app.emit("capture-error", format!("could not enable timestats: {e}"));
        let _ = session::finalize_session(&conn, session_id);
        let _ = app.emit("session-ended", session_id);
        return;
    }

    let start = Instant::now();
    let mut cpu_state = CpuState::new();

    // Prime the CPU/network baselines so the first reported tick has deltas.
    if config.metrics.cpu || config.metrics.net {
        let _ = metrics::collect(&serial, &package, &config.metrics, &mut cpu_state);
    }

    loop {
        if stop.load(Ordering::Relaxed) {
            break;
        }
        let tick_start = Instant::now();

        // Windowed sample: dump the accumulated stats, then clear for the next.
        let dump = match adb::shell(
            &serial,
            "dumpsys SurfaceFlinger --timestats -dump -clear",
        ) {
            Ok(d) => d,
            Err(e) => {
                let _ = app.emit("capture-error", format!("timestats dump failed: {e}"));
                break;
            }
        };

        let parsed = timestats::parse(&dump);
        let (frame, layer_name) = if mode == "global" {
            (timestats::metrics_from_global(&parsed), None)
        } else {
            match timestats::select_layer(&parsed, &package, &mode) {
                Some(l) => (
                    Some(timestats::metrics_from_layer(l)),
                    Some(l.layer_name.clone()),
                ),
                None => (None, None),
            }
        };

        let sys = metrics::collect(&serial, &package, &config.metrics, &mut cpu_state);

        let sample = Sample {
            t_ms: start.elapsed().as_millis() as u64,
            layer_name,
            frame,
            cpu_pct: sys.cpu_pct,
            mem_pss_mb: sys.mem_pss_mb,
            temp_c: sys.temp_c,
            current_ma: sys.current_ma,
            voltage_v: sys.voltage_v,
            power_mw: sys.power_mw,
            cpu_freq_mhz: sys.cpu_freq_mhz,
            cpu_norm_pct: sys.cpu_norm_pct,
            gpu_pct: sys.gpu_pct,
            gpu_freq_mhz: sys.gpu_freq_mhz,
            batt_temp_c: sys.batt_temp_c,
            batt_level: sys.batt_level,
            net_rx_kbps: sys.net_rx_kbps,
            net_tx_kbps: sys.net_tx_kbps,
        };

        if let Err(e) = session::insert_sample(&conn, session_id, &sample) {
            // Surface persistence failures immediately — otherwise the live
            // charts keep streaming while nothing is being recorded.
            eprintln!("framescope: sample insert failed: {e}");
            let _ = app.emit("capture-error", format!("sample not saved: {e}"));
            break;
        }
        let _ = app.emit("sample", &sample);

        // Sleep the remainder of the interval, staying responsive to stop.
        let spent = tick_start.elapsed();
        if let Some(rem) = interval.checked_sub(spent) {
            sleep_interruptible(rem, &stop);
        }
    }

    let _ = adb::shell(&serial, "dumpsys SurfaceFlinger --timestats -disable");
    let _ = session::finalize_session(&conn, session_id);
    let _ = app.emit("session-ended", session_id);
}

fn sleep_interruptible(dur: Duration, stop: &Arc<AtomicBool>) {
    let step = Duration::from_millis(50);
    let mut left = dur;
    while left > Duration::ZERO {
        if stop.load(Ordering::Relaxed) {
            return;
        }
        let s = step.min(left);
        thread::sleep(s);
        left = left.saturating_sub(s);
    }
}
