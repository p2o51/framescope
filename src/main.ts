import "./styles.css";
import { listen } from "@tauri-apps/api/event";
import { save } from "@tauri-apps/plugin-dialog";
import { Charts } from "./charts";
import {
  api,
  type QrPairInfo,
  type Sample,
  type SessionMeta,
  type StartConfig,
} from "./api";

// ---------- element helpers ----------
const $ = <T extends HTMLElement = HTMLElement>(id: string) =>
  document.getElementById(id) as T;

const deviceSel = $<HTMLSelectElement>("device-select");
const packageSel = $<HTMLSelectElement>("package-select");
const layerMode = $<HTMLSelectElement>("layer-mode");
const intervalSel = $<HTMLSelectElement>("interval-select");
const deviceStatus = $("device-status");
const toggleBtn = $<HTMLButtonElement>("toggle-capture");
const captureHint = $("capture-hint");
const layerLine = $("layer-line");
const sessionList = $("session-list");
const toast = $("toast");

let charts: Charts;
let capturing = false;

// ---------- toast ----------
let toastTimer: number | undefined;
function showToast(msg: string, kind: "info" | "error" = "info") {
  toast.textContent = msg;
  toast.dataset.kind = kind;
  toast.classList.add("show");
  clearTimeout(toastTimer);
  toastTimer = window.setTimeout(() => toast.classList.remove("show"), 3200);
}

// ---------- tiles ----------
const tile = (id: string, v: string) => ($(id).textContent = v);

/** Running FPS series for the Var(FPS) stat (reset per capture/view). */
let fpsSeries: number[] = [];
function fpsStdDev(): number | null {
  if (fpsSeries.length < 2) return null;
  const mean = fpsSeries.reduce((a, b) => a + b, 0) / fpsSeries.length;
  const varsum = fpsSeries.reduce((a, b) => a + (b - mean) ** 2, 0);
  return Math.sqrt(varsum / fpsSeries.length);
}

function clearTiles() {
  ["t-avgfps", "t-p50", "t-p90", "t-p99", "t-var", "t-janky", "t-jank", "t-bigjank", "t-stutter", "t-dropped"]
    .forEach((id) => tile(id, "—"));
  $("t-hz").hidden = true;
  fpsSeries = [];
}

function updateTiles(s: Sample) {
  if (s.frame) {
    const f = s.frame;
    tile("t-avgfps", f.avg_fps.toFixed(1));
    // 0 means "recorded before P50 existed", not a real median
    tile("t-p50", f.fps_p50 > 0 ? f.fps_p50.toFixed(1) : "—");
    tile("t-p90", f.fps_p90.toFixed(1));
    tile("t-p99", f.fps_p99.toFixed(1));
    tile("t-janky", f.timeline_total > 0 ? f.janky_pct.toFixed(1) + "%" : "—");
    tile("t-jank", String(f.jank_count));
    tile("t-bigjank", String(f.big_jank_count));
    tile("t-stutter", f.stutter_pct.toFixed(1) + "%");
    tile("t-dropped", String(f.dropped_frames));
    const hz = f.render_hz ?? f.display_refresh_hz;
    if (hz != null && hz > 0) {
      const hzEl = $("t-hz");
      hzEl.hidden = false;
      hzEl.textContent =
        f.display_refresh_hz != null && f.render_hz != null && f.display_refresh_hz !== f.render_hz
          ? `${f.render_hz.toFixed(0)} / ${f.display_refresh_hz.toFixed(0)} Hz`
          : `${hz.toFixed(0)} Hz`;
    }
  }
  const sd = fpsStdDev();
  tile("t-var", sd != null ? sd.toFixed(1) : "—");

  const sysBits: string[] = [];
  if (s.cpu_pct != null) sysBits.push(`CPU ${s.cpu_pct.toFixed(0)}%`);
  if (s.cpu_freq_mhz != null) sysBits.push(`${(s.cpu_freq_mhz / 1000).toFixed(2)}GHz`);
  if (s.gpu_pct != null) sysBits.push(`GPU ${s.gpu_pct.toFixed(0)}%`);
  else if (s.gpu_freq_mhz != null) sysBits.push(`GPU ${s.gpu_freq_mhz.toFixed(0)}MHz`);
  if (s.mem_pss_mb != null) sysBits.push(`Mem ${s.mem_pss_mb.toFixed(0)}MB`);
  if (s.temp_c != null) sysBits.push(`Temp ${s.temp_c.toFixed(1)}°C`);
  if (s.batt_temp_c != null) sysBits.push(`Batt ${s.batt_temp_c.toFixed(1)}°C`);
  if (s.power_mw != null) sysBits.push(`Pwr ${s.power_mw.toFixed(0)}mW`);
  if (s.net_rx_kbps != null || s.net_tx_kbps != null)
    sysBits.push(`Net ↓${(s.net_rx_kbps ?? 0).toFixed(0)} ↑${(s.net_tx_kbps ?? 0).toFixed(0)}KB/s`);
  $("sys-sub").textContent = sysBits.length ? sysBits.join("  ·  ") : "no system data";
}

// ---------- devices ----------
async function refreshDevices() {
  try {
    const devices = await api.listDevices();
    const prev = deviceSel.value;
    deviceSel.innerHTML = "";
    if (devices.length === 0) {
      deviceSel.appendChild(new Option("No device", ""));
    } else {
      for (const d of devices) {
        const label = `${d.model ?? d.serial} (${d.serial})${d.state !== "device" ? " · " + d.state : ""}`;
        deviceSel.appendChild(new Option(label, d.serial));
      }
    }
    if (devices.some((d) => d.serial === prev)) deviceSel.value = prev;
    onDeviceChange();
  } catch (e) {
    showToast("adb error: " + e, "error");
  }
}

function currentSerial(): string {
  return deviceSel.value;
}

async function onDeviceChange() {
  const serial = currentSerial();
  deviceStatus.dataset.state = serial ? "on" : "off";
  packageSel.innerHTML = '<option value="">—</option>';
  if (!serial) {
    updateReady();
    return;
  }
  try {
    const pkgs = await api.listPackages(serial);
    for (const p of pkgs) {
      const opt = new Option((p.foreground ? "★ " : "") + p.package, p.package);
      packageSel.appendChild(opt);
    }
    const fg = pkgs.find((p) => p.foreground);
    if (fg) packageSel.value = fg.package;
  } catch (e) {
    showToast("Could not list packages: " + e, "error");
  }
  updateReady();
}

async function detectForeground() {
  const serial = currentSerial();
  if (!serial) return;
  try {
    const pkg = await api.foregroundPackage(serial);
    if (!pkg) return showToast("No foreground app detected", "error");
    if (![...packageSel.options].some((o) => o.value === pkg))
      packageSel.appendChild(new Option("★ " + pkg, pkg));
    packageSel.value = pkg;
    updateReady();
    showToast("Foreground app: " + pkg);
  } catch (e) {
    showToast("" + e, "error");
  }
}

function updateReady() {
  const ready = !!currentSerial() && !!packageSel.value;
  toggleBtn.disabled = !ready && !capturing;
  if (!capturing)
    captureHint.textContent = ready
      ? "Ready to capture."
      : "Select a device and app to begin.";
}

// ---------- capture ----------
async function startCapture() {
  const config: StartConfig = {
    serial: currentSerial(),
    package: packageSel.value,
    layer_mode: layerMode.value,
    interval_ms: parseInt(intervalSel.value, 10),
    metrics: {
      cpu: $<HTMLInputElement>("m-cpu").checked,
      mem: $<HTMLInputElement>("m-mem").checked,
      temp: $<HTMLInputElement>("m-temp").checked,
      power: $<HTMLInputElement>("m-power").checked,
      net: $<HTMLInputElement>("m-net").checked,
    },
  };
  try {
    charts.reset();
    clearTiles();
    await api.startCapture(config);
    capturing = true;
    toggleBtn.textContent = "Stop capture";
    toggleBtn.classList.add("recording");
    toggleBtn.disabled = false;
    captureHint.textContent = "Capturing… frames stream live below.";
    setConfigDisabled(true);
  } catch (e) {
    showToast("Failed to start: " + e, "error");
  }
}

async function stopCapture() {
  try {
    await api.stopCapture();
  } catch (e) {
    showToast("" + e, "error");
  }
  finishCapture();
}

function finishCapture() {
  capturing = false;
  toggleBtn.textContent = "Start capture";
  toggleBtn.classList.remove("recording");
  setConfigDisabled(false);
  updateReady();
  loadSessions();
}

function setConfigDisabled(d: boolean) {
  [deviceSel, packageSel, layerMode, intervalSel].forEach((e) => (e.disabled = d));
  ["m-cpu", "m-mem", "m-temp", "m-power", "m-net", "detect-foreground", "refresh-devices"].forEach(
    (id) => (($(id) as HTMLInputElement | HTMLButtonElement).disabled = d),
  );
}

// ---------- live sample handling ----------
function onSample(s: Sample) {
  const tSec = s.t_ms / 1000;
  if (s.frame) {
    charts.pushFrame(tSec, s.frame.avg_fps, s.frame.fps_p90, s.frame.fps_p99);
    charts.setHistogram(s.frame.histogram);
    fpsSeries.push(s.frame.avg_fps);
    layerLine.textContent = s.layer_name
      ? `Layer: ${s.layer_name}`
      : "No matching surface layer in this window.";
  } else {
    charts.pushFrame(tSec, null, null, null);
    layerLine.textContent = "No frames for the selected app in this window.";
  }
  charts.pushSystem(s.cpu_pct, s.gpu_pct, s.temp_c);
  updateTiles(s);
}

// ---------- sessions ----------
async function loadSessions() {
  try {
    const sessions = await api.listSessions();
    renderSessions(sessions);
  } catch (e) {
    showToast("" + e, "error");
  }
}

function fmtDate(sec: number): string {
  return new Date(sec * 1000).toLocaleString();
}

function renderSessions(sessions: SessionMeta[]) {
  if (sessions.length === 0) {
    sessionList.innerHTML = '<p class="empty">No recorded sessions yet.</p>';
    return;
  }
  sessionList.innerHTML = "";
  for (const s of sessions) {
    const card = document.createElement("div");
    card.className = "session-card";
    const dur = s.ended_at ? Math.round(s.ended_at - s.started_at) : null;
    card.innerHTML = `
      <div class="session-head">
        <span class="session-pkg" title="${s.package}">${s.package}</span>
        <span class="session-fps">${s.avg_fps != null ? s.avg_fps.toFixed(1) + " fps" : "—"}</span>
      </div>
      <div class="session-meta">
        ${fmtDate(s.started_at)} · ${s.sample_count} samples${dur != null ? " · " + dur + "s" : ""}
      </div>
      <div class="session-actions">
        <button data-act="view">View</button>
        <button data-act="csv">CSV</button>
        <button data-act="report">Report</button>
        <button data-act="del" class="danger">Delete</button>
      </div>`;
    card.querySelector('[data-act="view"]')!.addEventListener("click", () => viewSession(s));
    card.querySelector('[data-act="csv"]')!.addEventListener("click", () => exportSession(s));
    card.querySelector('[data-act="report"]')!.addEventListener("click", () => exportReport(s));
    card.querySelector('[data-act="del"]')!.addEventListener("click", () => deleteSession(s));
    sessionList.appendChild(card);
  }
}

async function viewSession(s: SessionMeta) {
  if (capturing) return showToast("Stop capture first.", "error");
  try {
    const samples = await api.sessionSamples(s.id);
    const t: number[] = [];
    const avg: (number | null)[] = [];
    const p90: (number | null)[] = [];
    const p99: (number | null)[] = [];
    const cpu: (number | null)[] = [];
    const gpu: (number | null)[] = [];
    const temp: (number | null)[] = [];
    let lastHist: import("./api").HistBucket[] | null = null;
    let last: Sample | null = null;
    let lastWithFrame: Sample | null = null;
    for (const sm of samples) {
      t.push(sm.t_ms / 1000);
      avg.push(sm.frame?.avg_fps ?? null);
      p90.push(sm.frame?.fps_p90 ?? null);
      p99.push(sm.frame?.fps_p99 ?? null);
      cpu.push(sm.cpu_pct);
      gpu.push(sm.gpu_pct);
      temp.push(sm.temp_c);
      if (sm.frame?.histogram) lastHist = sm.frame.histogram;
      if (sm.frame) lastWithFrame = sm;
      last = sm;
    }
    charts.load(t, avg, p90, p99, cpu, gpu, temp, lastHist ?? []);
    clearTiles();
    fpsSeries = samples
      .filter((x) => x.frame)
      .map((x) => x.frame!.avg_fps);
    if (lastWithFrame ?? last) updateTiles(lastWithFrame ?? last!);
    layerLine.textContent = `Reviewing session #${s.id} — ${s.package}`;
    showToast(`Loaded session #${s.id}`);
  } catch (e) {
    showToast("" + e, "error");
  }
}

async function exportReport(s: SessionMeta) {
  try {
    const samples = await api.sessionSamples(s.id);
    if (!samples.length) return showToast("Session has no samples.", "error");
    const { buildReport } = await import("./report");
    const html = buildReport(s, samples);
    const path = await save({
      defaultPath: `framescope-report-${s.id}.html`,
      filters: [{ name: "HTML report", extensions: ["html"] }],
    });
    if (!path) return;
    await api.writeTextFile(path, html);
    showToast("Report saved to " + path);
  } catch (e) {
    showToast("Report failed: " + e, "error");
  }
}

async function exportSession(s: SessionMeta) {
  try {
    const path = await save({
      defaultPath: `framescope-session-${s.id}.csv`,
      filters: [{ name: "CSV", extensions: ["csv"] }],
    });
    if (!path) return;
    await api.exportSessionCsv(s.id, path);
    showToast("Exported to " + path);
  } catch (e) {
    showToast("Export failed: " + e, "error");
  }
}

async function deleteSession(s: SessionMeta) {
  try {
    await api.deleteSession(s.id);
    loadSessions();
  } catch (e) {
    showToast("" + e, "error");
  }
}

// ---------- connect modal ----------
function setupConnectModal() {
  const modal = $("connect-modal");

  // ---- QR pairing ----
  let qrTimer: number | undefined;
  let qrDeadline = 0;
  const qrBox = $("qr-box");
  const qrStatus = $("qr-status");
  const qrRegen = $("qr-regen");

  const stopQr = () => {
    if (qrTimer) clearInterval(qrTimer);
    qrTimer = undefined;
  };

  async function startQr() {
    stopQr();
    qrRegen.hidden = true;
    qrStatus.className = "qr-status";
    qrStatus.textContent = "Generating code…";
    qrBox.innerHTML = "";
    let info: QrPairInfo;
    try {
      info = await api.qrPairInfo();
    } catch (e) {
      qrStatus.className = "qr-status err";
      qrStatus.textContent = "" + e;
      return;
    }
    qrBox.innerHTML = info.qr_svg;
    qrStatus.textContent = "Waiting for the phone to scan…";
    qrDeadline = Date.now() + 90_000;
    qrTimer = window.setInterval(async () => {
      if (Date.now() > qrDeadline) {
        stopQr();
        qrStatus.textContent = "Code expired.";
        qrRegen.hidden = false;
        return;
      }
      let st;
      try {
        st = await api.qrPairPoll(info.service, info.password);
      } catch {
        return; // transient; keep polling
      }
      if (st.state === "waiting") return;
      stopQr();
      if (st.state === "connected" || st.state === "paired") {
        qrStatus.className = "qr-status ok";
        qrStatus.textContent = st.message;
        await refreshDevices();
        showToast("Device paired");
      } else {
        qrStatus.className = "qr-status err";
        qrStatus.textContent = st.message;
        qrRegen.hidden = false;
      }
    }, 1600);
  }
  qrRegen.addEventListener("click", startQr);

  const close = () => {
    modal.hidden = true;
    stopQr();
  };
  $("open-connect").addEventListener("click", () => (modal.hidden = false));
  $("connect-close").addEventListener("click", close);
  modal.addEventListener("click", (e) => e.target === modal && close());
  document.addEventListener(
    "keydown",
    (e) => e.key === "Escape" && !modal.hidden && close(),
  );

  const tabs = modal.querySelectorAll<HTMLButtonElement>(".mtab");
  tabs.forEach((tab) =>
    tab.addEventListener("click", () => {
      tabs.forEach((t) => t.classList.toggle("active", t === tab));
      modal.querySelectorAll<HTMLElement>(".mpanel").forEach((p) => {
        p.hidden = p.dataset.panel !== tab.dataset.tab;
      });
      if (tab.dataset.tab === "qr") startQr();
      else stopQr();
    }),
  );

  $("usb-refresh").addEventListener("click", async () => {
    await refreshDevices();
    showToast("Device list refreshed");
  });

  const result = $("connect-result");
  const showResult = (msg: string) => {
    result.hidden = false;
    result.textContent = msg;
  };

  const runWith = async (btnId: string, fn: () => Promise<string>) => {
    const btn = $<HTMLButtonElement>(btnId);
    btn.disabled = true;
    try {
      showResult(await fn());
      await refreshDevices();
    } catch (e) {
      showResult("" + e);
    } finally {
      btn.disabled = false;
    }
  };

  $("pair-btn").addEventListener("click", () => {
    const host = $<HTMLInputElement>("pair-host").value.trim();
    const code = $<HTMLInputElement>("pair-code").value.trim();
    if (!host || !code)
      return showToast("Enter the pairing IP:port and code", "error");
    runWith("pair-btn", () => api.adbPair(host, code));
  });

  $("conn-btn").addEventListener("click", () => {
    const host = $<HTMLInputElement>("conn-host").value.trim();
    if (!host) return showToast("Enter the device IP:port", "error");
    runWith("conn-btn", () => api.adbConnect(host));
  });
}

// ---------- wiring ----------
function init() {
  charts = new Charts($("chart-fps"), $("chart-sys"), $("chart-hist"));
  $("refresh-devices").addEventListener("click", refreshDevices);
  deviceSel.addEventListener("change", onDeviceChange);
  packageSel.addEventListener("change", updateReady);
  $("detect-foreground").addEventListener("click", detectForeground);
  toggleBtn.addEventListener("click", () => (capturing ? stopCapture() : startCapture()));
  setupConnectModal();

  listen<Sample>("sample", (e) => onSample(e.payload));
  listen<string>("session-ended", () => {
    showToast("Session saved.");
    finishCapture();
  });
  listen<string>("capture-error", (e) => {
    showToast("Capture error: " + e.payload, "error");
    finishCapture();
  });

  refreshDevices();
  loadSessions();
}

window.addEventListener("DOMContentLoaded", init);
