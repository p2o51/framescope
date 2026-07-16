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
}

export interface MetricToggles {
  cpu: boolean;
  mem: boolean;
  temp: boolean;
  power: boolean;
}

export interface StartConfig {
  serial: string;
  package: string;
  layer_mode: string; // "auto" | "package" | "global"
  interval_ms: number;
  metrics: MetricToggles;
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
  startCapture: (config: StartConfig) =>
    invoke<number>("start_capture", { config }),
  stopCapture: () => invoke<void>("stop_capture"),
  listSessions: () => invoke<SessionMeta[]>("list_sessions"),
  sessionSamples: (id: number) =>
    invoke<Sample[]>("session_samples", { id }),
  exportSessionCsv: (id: number, path: string) =>
    invoke<void>("export_session_csv", { id, path }),
  deleteSession: (id: number) => invoke<void>("delete_session", { id }),
};
