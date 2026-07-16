//! Live end-to-end probe of the capture pipeline against a connected device.
//!
//! Run with a device/emulator attached:
//!     cargo run --example probe
//!
//! It exercises the exact adb + timestats + metrics code the GUI uses, without
//! the Tauri shell, so the core can be verified from the command line.

use framescope_lib::metrics::{self, CpuState};
use framescope_lib::model::MetricToggles;
use framescope_lib::{adb, timestats};
use std::{thread, time::Duration};

fn main() {
    println!("== FrameScope live probe ==");

    let devices = match adb::list_devices() {
        Ok(d) => d,
        Err(e) => {
            eprintln!("adb error: {e}");
            std::process::exit(1);
        }
    };
    println!("devices: {:?}", devices);
    let dev = match devices.iter().find(|d| d.state == "device") {
        Some(d) => d,
        None => {
            eprintln!("no device in 'device' state");
            std::process::exit(1);
        }
    };
    let serial = &dev.serial;
    println!("using: {} ({:?})", serial, dev.model);

    let pkg = adb::foreground_package(serial)
        .ok()
        .flatten()
        .unwrap_or_default();
    println!("foreground package: {pkg:?}");

    // Enable + clear, generate some frames, then windowed dump.
    adb::shell(serial, "dumpsys SurfaceFlinger --timestats -enable -clear").unwrap();
    println!("timestats enabled; generating frames…");
    for _ in 0..4 {
        let _ = adb::shell(serial, "input swipe 500 1400 500 400 120");
    }
    thread::sleep(Duration::from_millis(1200));

    let dump = adb::shell(serial, "dumpsys SurfaceFlinger --timestats -dump -clear").unwrap();
    let parsed = timestats::parse(&dump);
    println!(
        "parsed {} layers; global timeline {}/{} janky",
        parsed.layers.len(),
        parsed.global_janky_frames,
        parsed.global_timeline_total
    );
    for l in &parsed.layers {
        println!(
            "  layer: {:<60} pkg={:<24} frames={} avgFPS={:.1}",
            truncate(&l.layer_name, 60),
            l.package_name,
            l.total_frames,
            l.average_fps
        );
    }

    match timestats::select_layer(&parsed, &pkg, "auto") {
        Some(l) => {
            let m = timestats::metrics_from_layer(l);
            println!("\n-- metrics for selected layer --");
            println!("  layer         : {}", l.layer_name);
            println!("  avg FPS       : {:.1}", m.avg_fps);
            println!("  P90 FPS       : {:.1}  (frametime {:.1} ms)", m.fps_p90, m.frametime_p90_ms);
            println!("  1% Low (P99)  : {:.1}  (frametime {:.1} ms)", m.fps_p99, m.frametime_p99_ms);
            println!("  jank >84ms    : {}", m.jank_count);
            println!("  bigjank >125ms: {}", m.big_jank_count);
            println!("  stutter %     : {:.1}", m.stutter_pct);
            println!("  janky %       : {:.1}  ({}/{})", m.janky_pct, m.janky_frames, m.timeline_total);
            println!("  dropped       : {}", m.dropped_frames);
            println!("  histogram buckets: {}", m.histogram.len());
        }
        None => println!("\n(no layer matched package {pkg:?})"),
    }

    // Extended metrics: two reads so CPU/network have deltas.
    let toggles = MetricToggles { cpu: true, mem: true, temp: true, power: true, net: true };
    let mut cpu_state = CpuState::new();
    let _ = metrics::collect(serial, &pkg, &toggles, &mut cpu_state);
    thread::sleep(Duration::from_millis(800));
    let s = metrics::collect(serial, &pkg, &toggles, &mut cpu_state);
    println!("\n-- extended metrics --");
    println!("  CPU %    : {:?}", s.cpu_pct.map(round1));
    println!("  CPU freq : {:?} MHz (norm {:?}%)", s.cpu_freq_mhz.map(round1), s.cpu_norm_pct.map(round1));
    println!("  GPU      : {:?} % @ {:?} MHz", s.gpu_pct.map(round1), s.gpu_freq_mhz.map(round1));
    println!("  Mem PSS  : {:?} MB", s.mem_pss_mb.map(round1));
    println!("  Temp     : {:?} °C (batt {:?} °C, level {:?}%)", s.temp_c.map(round1), s.batt_temp_c.map(round1), s.batt_level.map(round1));
    println!("  Current  : {:?} mA", s.current_ma.map(round1));
    println!("  Voltage  : {:?} V", s.voltage_v.map(round1));
    println!("  Power    : {:?} mW", s.power_mw.map(round1));
    println!("  Net      : ↓{:?} ↑{:?} KB/s", s.net_rx_kbps.map(round1), s.net_tx_kbps.map(round1));

    adb::shell(serial, "dumpsys SurfaceFlinger --timestats -disable").unwrap();
    println!("\ntimestats disabled. probe done.");
}

fn round1(v: f64) -> f64 {
    (v * 10.0).round() / 10.0
}

fn truncate(s: &str, n: usize) -> String {
    if s.len() <= n {
        s.to_string()
    } else {
        format!("{}…", &s[..n - 1])
    }
}
