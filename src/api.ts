import { invoke } from "@tauri-apps/api/core";

// ---- Shared types (mirror src-tauri/src/model.rs) ----

export interface DeviceInfo {
  serial: string;
  state: string;
  model: string | null;
}

export interface PackageInfo {
  package: string;
  foreground: boolean;
}

export interface HistBucket {
  ms: number;
  count: number;
}

export interface FrameMetrics {
  avg_fps: number;
  fps_p90: number;
  fps_p99: number;
  frametime_p90_ms: number;
  frametime_p99_ms: number;
  total_frames: number;
  dropped_frames: number;
  jank_count: number;
  big_jank_count: number;
  stutter_pct: number;
  janky_frames: number;
  timeline_total: number;
  janky_pct: number;
  fps_p50: number;
  display_refresh_hz: number | null;
  render_hz: number | null;
  histogram: HistBucket[];
}

export interface Sample {
  t_ms: number;
  layer_name: string | null;
  frame: FrameMetrics | null;
  cpu_pct: number | null;
  mem_pss_mb: number | null;
  temp_c: number | null;
  current_ma: number | null;
  voltage_v: number | null;
  power_mw: number | null;
  cpu_freq_mhz: number | null;
  cpu_norm_pct: number | null;
  gpu_pct: number | null;
  gpu_freq_mhz: number | null;
  batt_temp_c: number | null;
  batt_level: number | null;
  net_rx_kbps: number | null;
  net_tx_kbps: number | null;
}

export interface MetricToggles {
  cpu: boolean;
  mem: boolean;
  temp: boolean;
  power: boolean;
  net: boolean;
}

export interface StartConfig {
  serial: string;
  package: string;
  layer_mode: string; // "auto" | "package" | "global"
  interval_ms: number;
  metrics: MetricToggles;
}

export interface QrPairInfo {
  service: string;
  password: string;
  qr_svg: string;
}

export interface QrPairStatus {
  state: "waiting" | "paired" | "connected" | "error";
  message: string;
  serial: string | null;
}

export interface SessionMeta {
  id: number;
  name: string;
  device: string;
  package: string;
  layer_mode: string;
  started_at: number;
  ended_at: number | null;
  interval_ms: number;
  sample_count: number;
  avg_fps: number | null;
}

// ---- Command wrappers ----

export const api = {
  listDevices: () => invoke<DeviceInfo[]>("list_devices"),
  listPackages: (serial: string) =>
    invoke<PackageInfo[]>("list_packages", { serial }),
  foregroundPackage: (serial: string) =>
    invoke<string | null>("foreground_package", { serial }),
  adbPair: (hostport: string, code: string) =>
    invoke<string>("adb_pair", { hostport, code }),
  adbConnect: (hostport: string) =>
    invoke<string>("adb_connect", { hostport }),
  qrPairInfo: () => invoke<QrPairInfo>("qr_pair_info"),
  qrPairPoll: (service: string, password: string) =>
    invoke<QrPairStatus>("qr_pair_poll", { service, password }),
  startCapture: (config: StartConfig) =>
    invoke<number>("start_capture", { config }),
  stopCapture: () => invoke<void>("stop_capture"),
  listSessions: () => invoke<SessionMeta[]>("list_sessions"),
  sessionSamples: (id: number) =>
    invoke<Sample[]>("session_samples", { id }),
  exportSessionCsv: (id: number, path: string) =>
    invoke<void>("export_session_csv", { id, path }),
  deleteSession: (id: number) => invoke<void>("delete_session", { id }),
  writeTextFile: (path: string, content: string) =>
    invoke<void>("write_text_file", { path, content }),
};
