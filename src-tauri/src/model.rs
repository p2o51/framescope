//! Serde types shared across the Rust backend and the TypeScript frontend.
//! Keep field names in sync with `src/api.ts`.

use serde::{Deserialize, Serialize};

#[derive(Serialize, Clone, Debug)]
pub struct DeviceInfo {
    pub serial: String,
    pub state: String,
    pub model: Option<String>,
}

#[derive(Serialize, Clone, Debug)]
pub struct PackageInfo {
    pub package: String,
    pub foreground: bool,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct HistBucket {
    pub ms: u32,
    pub count: u64,
}

/// One window's worth of frame statistics derived from timestats.
#[derive(Serialize, Deserialize, Clone, Debug, Default)]
pub struct FrameMetrics {
    pub avg_fps: f64,
    pub fps_p90: f64,
    pub fps_p99: f64,
    pub frametime_p90_ms: f64,
    pub frametime_p99_ms: f64,
    pub total_frames: u64,
    pub dropped_frames: u64,
    /// Approximate jank: frames with present-to-present > 84 ms (2 film frames).
    pub jank_count: u64,
    /// Approximate big-jank: frames with present-to-present > 125 ms.
    pub big_jank_count: u64,
    /// Approximate stutter: long-frame time / total frame time (%).
    pub stutter_pct: f64,
    /// SurfaceFlinger FrameTimeline janky-frame count (precise, Android 12+).
    pub janky_frames: u64,
    pub timeline_total: u64,
    pub janky_pct: f64,
    /// Median FPS from the same cumulative-distribution method as P90/P99.
    #[serde(default)]
    pub fps_p50: f64,
    /// Panel refresh rate / app render rate reported by SurfaceFlinger (Hz).
    #[serde(default)]
    pub display_refresh_hz: Option<f64>,
    #[serde(default)]
    pub render_hz: Option<f64>,
    pub histogram: Vec<HistBucket>,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Sample {
    pub t_ms: u64,
    pub layer_name: Option<String>,
    pub frame: Option<FrameMetrics>,
    pub cpu_pct: Option<f64>,
    pub mem_pss_mb: Option<f64>,
    pub temp_c: Option<f64>,
    pub current_ma: Option<f64>,
    pub voltage_v: Option<f64>,
    pub power_mw: Option<f64>,
    /// Core-count-weighted mean of per-cluster scaling_cur_freq (MHz).
    #[serde(default)]
    pub cpu_freq_mhz: Option<f64>,
    /// PerfDog-style normalised CPU%: usage × (weighted cur/max frequency).
    #[serde(default)]
    pub cpu_norm_pct: Option<f64>,
    /// GPU busy % (Adreno kgsl / Mali gpu_busy; unavailable on Tensor).
    #[serde(default)]
    pub gpu_pct: Option<f64>,
    #[serde(default)]
    pub gpu_freq_mhz: Option<f64>,
    #[serde(default)]
    pub batt_temp_c: Option<f64>,
    #[serde(default)]
    pub batt_level: Option<f64>,
    /// Device-wide wlan/cellular throughput (KB/s), diffed per window.
    #[serde(default)]
    pub net_rx_kbps: Option<f64>,
    #[serde(default)]
    pub net_tx_kbps: Option<f64>,
}

#[derive(Deserialize, Clone, Debug)]
pub struct MetricToggles {
    pub cpu: bool,
    pub mem: bool,
    pub temp: bool,
    pub power: bool,
    #[serde(default = "default_true")]
    pub net: bool,
}

fn default_true() -> bool {
    true
}

#[derive(Deserialize, Clone, Debug)]
pub struct StartConfig {
    pub serial: String,
    pub package: String,
    pub layer_mode: String,
    pub interval_ms: u64,
    pub metrics: MetricToggles,
}

#[derive(Serialize, Clone, Debug)]
pub struct QrPairInfo {
    pub service: String,
    pub password: String,
    pub qr_svg: String,
}

#[derive(Serialize, Clone, Debug)]
pub struct QrPairStatus {
    /// "waiting" | "paired" | "connected" | "error"
    pub state: String,
    pub message: String,
    pub serial: Option<String>,
}

#[derive(Serialize, Clone, Debug)]
pub struct SessionMeta {
    pub id: i64,
    pub name: String,
    pub device: String,
    pub package: String,
    pub layer_mode: String,
    pub started_at: i64,
    pub ended_at: Option<i64>,
    pub interval_ms: i64,
    pub sample_count: i64,
    pub avg_fps: Option<f64>,
}
