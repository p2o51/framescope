// Self-contained HTML session report: summary table + pure-SVG charts,
// with the app's fonts embedded as data URIs. No runtime JS in the output.

import gsfFont from "./fonts/GoogleSansFlex-latin.woff2?inline";
import jbmFont from "./fonts/JetBrainsMono-latin.woff2?inline";
import type { Sample, SessionMeta } from "./api";

const C = {
  bg: "#0a0f1c",
  surface: "#111a2c",
  border: "rgba(255,255,255,0.07)",
  text: "#e8eaf2",
  muted: "#8a92a6",
  accent: "#c0c1ff",
  p90: "#6fb89b",
  p99: "#dd8e6a",
  gpu: "#9b9de0",
  temp: "#d3a45e",
};

// ---------- small stat helpers ----------
const vals = (xs: (number | null | undefined)[]) =>
  xs.filter((v): v is number => v != null && isFinite(v));
const mean = (xs: number[]) =>
  xs.length ? xs.reduce((a, b) => a + b, 0) / xs.length : null;
const stddev = (xs: number[]) => {
  if (xs.length < 2) return null;
  const m = mean(xs)!;
  return Math.sqrt(xs.reduce((a, b) => a + (b - m) ** 2, 0) / xs.length);
};
const fmt = (v: number | null | undefined, d = 1, suffix = "") =>
  v == null || !isFinite(v) ? "—" : v.toFixed(d) + suffix;

// ---------- SVG chart builders ----------
function esc(s: string): string {
  return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
}

interface Series {
  label: string;
  color: string;
  data: (number | null)[];
}

/** Multi-line chart with left axis; skips gaps, marks lone points. */
function lineChart(t: number[], series: Series[], height = 220): string {
  const W = 960;
  const PAD = { l: 44, r: 12, t: 10, b: 24 };
  const all = vals(series.flatMap((s) => s.data));
  if (!t.length || !all.length) {
    return `<div class="empty">no data</div>`;
  }
  const tMin = t[0];
  const tMax = t[t.length - 1] || 1;
  let yMin = Math.min(...all);
  let yMax = Math.max(...all);
  if (yMax === yMin) {
    yMax += 1;
    yMin -= 1;
  }
  const yPad = (yMax - yMin) * 0.08;
  const dataMin = yMin;
  yMin -= yPad;
  yMax += yPad;
  if (dataMin >= 0 && yMin < 0) yMin = 0; // never pad below zero for non-negative data
  const X = (x: number) =>
    PAD.l + ((x - tMin) / (tMax - tMin || 1)) * (W - PAD.l - PAD.r);
  const Y = (y: number) =>
    PAD.t + (1 - (y - yMin) / (yMax - yMin)) * (height - PAD.t - PAD.b);

  let g = "";
  // grid + y labels (4 steps)
  for (let i = 0; i <= 4; i++) {
    const yv = yMin + ((yMax - yMin) * i) / 4;
    const y = Y(yv);
    g += `<line x1="${PAD.l}" y1="${y}" x2="${W - PAD.r}" y2="${y}" stroke="${C.border}"/>`;
    g += `<text x="${PAD.l - 6}" y="${y + 3}" text-anchor="end" class="ax">${yv.toFixed(0)}</text>`;
  }
  // x labels (6 steps)
  for (let i = 0; i <= 6; i++) {
    const tv = tMin + ((tMax - tMin) * i) / 6;
    g += `<text x="${X(tv)}" y="${height - 6}" text-anchor="middle" class="ax">${tv.toFixed(0)}s</text>`;
  }
  for (const s of series) {
    // split into contiguous runs so gaps stay visible
    let run: string[] = [];
    const runs: string[][] = [];
    s.data.forEach((v, i) => {
      if (v == null || !isFinite(v)) {
        if (run.length) runs.push(run);
        run = [];
      } else {
        run.push(`${X(t[i]).toFixed(1)},${Y(v).toFixed(1)}`);
      }
    });
    if (run.length) runs.push(run);
    for (const r of runs) {
      if (r.length === 1) {
        const [x, y] = r[0].split(",");
        g += `<circle cx="${x}" cy="${y}" r="2.5" fill="${s.color}"/>`;
      } else {
        g += `<polyline points="${r.join(" ")}" fill="none" stroke="${s.color}" stroke-width="1.8" stroke-linejoin="round" stroke-linecap="round"/>`;
      }
    }
  }
  return `<svg viewBox="0 0 ${W} ${height}" xmlns="http://www.w3.org/2000/svg">${g}</svg>`;
}

function histChart(hist: { ms: number; count: number }[], height = 200): string {
  const shownMax = hist.reduce((m, b, i) => (b.count > 0 ? i : m), 0);
  const shown = hist.slice(0, Math.min(hist.length, shownMax + 3));
  const total = shown.reduce((a, b) => a + b.count, 0);
  if (!total) return `<div class="empty">no data</div>`;
  const W = 960;
  const PAD = { l: 44, r: 12, t: 10, b: 34 };
  const peak = Math.max(...shown.map((b) => b.count));
  const bw = (W - PAD.l - PAD.r) / shown.length;
  let g = "";
  for (let i = 0; i <= 3; i++) {
    const yv = (peak * i) / 3;
    const y = PAD.t + (1 - yv / peak) * (height - PAD.t - PAD.b);
    g += `<line x1="${PAD.l}" y1="${y}" x2="${W - PAD.r}" y2="${y}" stroke="${C.border}"/>`;
    g += `<text x="${PAD.l - 6}" y="${y + 3}" text-anchor="end" class="ax">${Math.round(yv)}</text>`;
  }
  shown.forEach((b, i) => {
    const h = (b.count / peak) * (height - PAD.t - PAD.b);
    const x = PAD.l + i * bw;
    if (b.count > 0)
      g += `<rect x="${(x + bw * 0.08).toFixed(1)}" y="${(height - PAD.b - h).toFixed(1)}" width="${(bw * 0.84).toFixed(1)}" height="${h.toFixed(1)}" fill="${C.accent}55" stroke="${C.accent}" stroke-width="0.8"/>`;
    if (i % Math.ceil(shown.length / 14) === 0)
      g += `<text x="${(x + bw / 2).toFixed(1)}" y="${height - 8}" text-anchor="middle" class="ax">${b.ms}ms</text>`;
  });
  return `<svg viewBox="0 0 ${W} ${height}" xmlns="http://www.w3.org/2000/svg">${g}</svg>`;
}

// ---------- report ----------
export function buildReport(meta: SessionMeta, samples: Sample[]): string {
  const t = samples.map((s) => s.t_ms / 1000);
  const framed = samples.filter((s) => s.frame);
  const avg = vals(framed.map((s) => s.frame!.avg_fps));
  const durS = samples.length ? samples[samples.length - 1].t_ms / 1000 : 0;

  // energy: integrate power over sample gaps
  let energyMwh = 0;
  let havePower = false;
  for (let i = 1; i < samples.length; i++) {
    const p = samples[i].power_mw;
    if (p != null) {
      havePower = true;
      energyMwh += (p * (samples[i].t_ms - samples[i - 1].t_ms)) / 3_600_000;
    }
  }
  const battLevels = vals(samples.map((s) => s.batt_level));
  const battDrop = battLevels.length >= 2 ? battLevels[0] - battLevels[battLevels.length - 1] : null;

  const lastF = framed.length ? framed[framed.length - 1].frame! : null;
  const hz = lastF ? (lastF.render_hz ?? lastF.display_refresh_hz) : null;

  const sumRow = (label: string, value: string, note = "") =>
    `<tr><td>${esc(label)}</td><td class="num">${value}</td><td class="note">${esc(note)}</td></tr>`;

  const jankTotal = framed.reduce((a, s) => a + s.frame!.jank_count, 0);
  const bigJankTotal = framed.reduce((a, s) => a + s.frame!.big_jank_count, 0);
  const droppedTotal = framed.reduce((a, s) => a + s.frame!.dropped_frames, 0);
  const frameTotal = framed.reduce((a, s) => a + s.frame!.total_frames, 0);
  const jankyPcts = vals(framed.filter((s) => s.frame!.timeline_total > 0).map((s) => s.frame!.janky_pct));

  const rows = [
    sumRow("Avg FPS", fmt(mean(avg)), "mean of window averages"),
    sumRow("Min / Max FPS", `${fmt(avg.length ? Math.min(...avg) : null)} / ${fmt(avg.length ? Math.max(...avg) : null)}`, "worst / best window"),
    sumRow("P50 / P90 / 1% Low", `${fmt(mean(vals(framed.map((s) => s.frame!.fps_p50)).filter((v) => v > 0)))} / ${fmt(mean(vals(framed.map((s) => s.frame!.fps_p90))))} / ${fmt(mean(vals(framed.map((s) => s.frame!.fps_p99))))}`, "histogram cumulative-distribution method"),
    sumRow("Var(FPS)", fmt(stddev(avg)), "std-dev of window FPS"),
    sumRow("Refresh rate", hz != null ? `${hz.toFixed(0)} Hz` : "—", "render / panel rate"),
    sumRow("Frames", String(frameTotal), `${droppedTotal} dropped`),
    sumRow("Jank / BigJank", `${jankTotal} / ${bigJankTotal}`, ">84ms / >125ms (approx)"),
    sumRow("Janky frames", fmt(mean(jankyPcts), 1, "%"), "SurfaceFlinger FrameTimeline"),
    sumRow("Stutter", fmt(mean(vals(framed.map((s) => s.frame!.stutter_pct))), 1, "%"), "long-frame time ratio (approx)"),
    sumRow("CPU", `${fmt(mean(vals(samples.map((s) => s.cpu_pct))))}% · ${fmt(mean(vals(samples.map((s) => s.cpu_freq_mhz ? s.cpu_freq_mhz / 1000 : null))), 2)} GHz`, `peak ${fmt(vals(samples.map((s) => s.cpu_pct)).length ? Math.max(...vals(samples.map((s) => s.cpu_pct))) : null)}% · norm ${fmt(mean(vals(samples.map((s) => s.cpu_norm_pct))))}%`),
    sumRow("GPU", vals(samples.map((s) => s.gpu_pct)).length ? fmt(mean(vals(samples.map((s) => s.gpu_pct))), 1, "%") : fmt(mean(vals(samples.map((s) => s.gpu_freq_mhz))), 0, " MHz"), "busy % where the SoC exposes it"),
    sumRow("Memory (PSS)", fmt(mean(vals(samples.map((s) => s.mem_pss_mb))), 0, " MB"), `peak ${fmt(vals(samples.map((s) => s.mem_pss_mb)).length ? Math.max(...vals(samples.map((s) => s.mem_pss_mb))) : null, 0, " MB")}`),
    sumRow("Temperature", `${fmt(vals(samples.map((s) => s.temp_c)).length ? Math.max(...vals(samples.map((s) => s.temp_c))) : null)} °C`, `battery peak ${fmt(vals(samples.map((s) => s.batt_temp_c)).length ? Math.max(...vals(samples.map((s) => s.batt_temp_c))) : null)} °C`),
    sumRow("Power", fmt(mean(vals(samples.map((s) => s.power_mw))), 0, " mW"), havePower ? `energy ${energyMwh.toFixed(1)} mWh${battDrop != null ? ` · battery ${battDrop >= 0 ? "−" + battDrop.toFixed(0) : "+" + (-battDrop).toFixed(0)}%` : ""}` : ""),
    sumRow("Network", `↓${fmt(mean(vals(samples.map((s) => s.net_rx_kbps))), 1)} · ↑${fmt(mean(vals(samples.map((s) => s.net_tx_kbps))), 1)} KB/s`, "device-wide wifi+cellular"),
  ].join("");

  const fpsSvg = lineChart(t, [
    { label: "avg", color: C.accent, data: samples.map((s) => s.frame?.avg_fps ?? null) },
    { label: "P90", color: C.p90, data: samples.map((s) => s.frame?.fps_p90 ?? null) },
    { label: "1% low", color: C.p99, data: samples.map((s) => s.frame?.fps_p99 ?? null) },
  ]);
  const sysSvg = lineChart(t, [
    { label: "CPU %", color: C.p90, data: samples.map((s) => s.cpu_pct) },
    { label: "GPU %", color: C.gpu, data: samples.map((s) => s.gpu_pct) },
    { label: "Temp °C", color: C.temp, data: samples.map((s) => s.temp_c) },
  ]);
  const pwrSvg = lineChart(t, [
    { label: "Power mW", color: C.p99, data: samples.map((s) => s.power_mw) },
  ]);
  let lastHist: { ms: number; count: number }[] = [];
  for (const s of framed) if (s.frame!.histogram?.length) lastHist = s.frame!.histogram;

  const started = new Date(meta.started_at * 1000);

  const leg = (items: [string, string][]) =>
    `<span class="leg">${items.map(([l, c]) => `<span><i style="background:${c}"></i>${esc(l)}</span>`).join("")}</span>`;

  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>FrameScope report — ${esc(meta.package)}</title>
<style>
@font-face{font-family:"Google Sans Flex";font-weight:400 700;font-display:swap;src:url(${gsfFont}) format("woff2")}
@font-face{font-family:"JetBrains Mono";font-weight:400 600;font-display:swap;src:url(${jbmFont}) format("woff2")}
:root{color-scheme:dark}
*{box-sizing:border-box}
body{margin:0;background:${C.bg};color:${C.text};font:14px/1.5 "Google Sans Flex",system-ui,sans-serif;-webkit-font-smoothing:antialiased}
.wrap{max-width:1020px;margin:0 auto;padding:36px 28px 64px}
h1{font-size:21px;letter-spacing:-.01em;margin:0}
h2{font-size:14px;margin:0 0 10px}
.sub{color:${C.muted};font-size:12.5px;margin:6px 0 26px}
.sub .num{color:${C.text}}
.num{font-family:"JetBrains Mono",monospace;font-variant-numeric:tabular-nums}
.card{background:${C.surface};border:1px solid ${C.border};border-radius:14px;padding:18px 20px;margin-bottom:16px}
table{width:100%;border-collapse:collapse;font-size:13px}
td{padding:7px 10px;border-top:1px solid ${C.border}}
tr:first-child td{border-top:0}
td:first-child{color:${C.muted};width:170px}
td.note{color:${C.muted};font-size:11.5px;text-align:right}
svg{width:100%;height:auto;display:block}
.ax{fill:${C.muted};font:10px "JetBrains Mono",monospace}
.chart-head{display:flex;align-items:baseline;gap:14px;margin-bottom:8px}
.leg{display:inline-flex;gap:12px;font:11px "JetBrains Mono",monospace;color:${C.muted}}
.leg i{display:inline-block;width:8px;height:3px;border-radius:2px;margin-right:5px;vertical-align:middle}
.empty{color:${C.muted};font-size:12px;padding:20px 0}
.foot{color:${C.muted};font-size:11px;margin-top:28px}
@media print{body{background:#fff;color:#111}.card{border-color:#ddd;background:#fff}}
</style></head><body><div class="wrap">
<h1>FrameScope session report</h1>
<p class="sub"><span class="num">${esc(meta.package)}</span> · ${esc(meta.device)} · ${started.toLocaleString()} · <span class="num">${durS.toFixed(0)}s</span> · ${samples.length} samples @ ${meta.interval_ms}ms · layer mode: ${esc(meta.layer_mode)}</p>
<div class="card"><h2>Summary</h2><table>${rows}</table></div>
<div class="card"><div class="chart-head"><h2>Frame rate</h2>${leg([["avg", C.accent], ["P90", C.p90], ["1% low", C.p99]])}</div>${fpsSvg}</div>
<div class="card"><div class="chart-head"><h2>System</h2>${leg([["CPU %", C.p90], ["GPU %", C.gpu], ["Temp °C", C.temp]])}</div>${sysSvg}</div>
<div class="card"><div class="chart-head"><h2>Power</h2>${leg([["mW", C.p99]])}</div>${pwrSvg}</div>
<div class="card"><div class="chart-head"><h2>Frame-time distribution</h2><span class="leg">present-to-present · last window</span></div>${histChart(lastHist)}</div>
<p class="foot">Generated by FrameScope · SurfaceFlinger timestats profiler · session #${meta.id}</p>
</div></body></html>`;
}
