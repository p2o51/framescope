import uPlot from "uplot";
import "uplot/dist/uPlot.min.css";
import type { HistBucket } from "./api";

// Line colours — muted, kept in sync with the .sw-* swatches in styles.css.
const C = {
  grid: "rgba(255,255,255,0.05)",
  axis: "#8a92a6",
  avg: "#c0c1ff",
  p90: "#6fb89b",
  p99: "#dd8e6a",
  cpu: "#6fb89b",
  gpu: "#9b9de0",
  temp: "#d3a45e",
  bar: "#9b9de0",
};

const MONO = "'JetBrains Mono', ui-monospace, monospace";

function baseAxes(): uPlot.Axis[] {
  const font = "11px " + MONO;
  return [
    {
      stroke: C.axis,
      grid: { stroke: C.grid, width: 1 },
      ticks: { stroke: C.grid, width: 1 },
      font,
      values: (_u, splits) => splits.map((v) => v + "s"),
    },
  ];
}

function makeChart(
  el: HTMLElement,
  series: uPlot.Series[],
  axes: uPlot.Axis[],
): uPlot {
  const opts: uPlot.Options = {
    width: el.clientWidth || 600,
    height: el.clientHeight || 200,
    padding: [8, 12, 0, 8],
    cursor: { drag: { x: true, y: false } },
    legend: { show: false },
    scales: { x: { time: false } },
    series,
    axes,
  };
  return new uPlot(opts, [[]], el);
}

/** Line series helper. `spanGaps` bridges empty windows (e.g. frames that
 * only render intermittently) and uPlot shows points adaptively when the
 * data is sparse, so a single sample is still visible. */
function line(label: string, stroke: string, scale = "y"): uPlot.Series {
  return {
    label,
    stroke,
    width: 2,
    scale,
    spanGaps: true,
    points: { size: 5 },
    value: (_u, v) => (v == null ? "—" : v.toFixed(1)),
  };
}

export class Charts {
  private fps: uPlot;
  private sys: uPlot;
  private hist: uPlot;

  // rolling live buffers
  private t: number[] = [];
  private avg: (number | null)[] = [];
  private p90: (number | null)[] = [];
  private p99: (number | null)[] = [];
  private cpu: (number | null)[] = [];
  private gpu: (number | null)[] = [];
  private temp: (number | null)[] = [];

  constructor(fpsEl: HTMLElement, sysEl: HTMLElement, histEl: HTMLElement) {
    this.fps = makeChart(
      fpsEl,
      [
        {},
        { ...line("Avg", C.avg), width: 2.25 },
        line("P90", C.p90),
        line("1% Low", C.p99),
      ],
      [
        ...baseAxes(),
        { stroke: C.axis, grid: { stroke: C.grid, width: 1 }, font: "11px " + MONO },
      ],
    );

    this.sys = makeChart(
      sysEl,
      [
        {},
        line("CPU %", C.cpu, "cpu"),
        line("GPU %", C.gpu, "cpu"),
        line("Temp °C", C.temp, "temp"),
      ],
      [
        ...baseAxes(),
        { scale: "cpu", stroke: C.cpu, grid: { stroke: C.grid, width: 1 }, font: "11px " + MONO },
        { scale: "temp", stroke: C.temp, side: 1, grid: { show: false }, font: "11px " + MONO },
      ],
    );
    // Register the extra scales referenced by the series above.
    (this.sys as any).scales; // no-op; scales auto-created from series

    this.hist = new uPlot(
      {
        width: histEl.clientWidth || 600,
        height: histEl.clientHeight || 180,
        padding: [8, 12, 0, 8],
        legend: { show: false },
        cursor: { show: true, drag: { x: false, y: false } },
        scales: { x: { time: false } },
        series: [
          {},
          {
            label: "frames",
            stroke: C.bar,
            fill: C.bar + "33",
            paths: uPlot.paths.bars!({ size: [0.86, 100] }),
            points: { show: false },
          },
        ],
        axes: [
          {
            stroke: C.axis,
            grid: { show: false },
            font: "10px " + MONO,
            // x holds bucket index; label with the ms value we stash on the chart
            values: (u, splits) =>
              splits.map((i) => {
                const ms = (u as any)._bucketMs?.[i];
                return ms == null ? "" : ms + "ms";
              }),
            rotate: -45,
          },
          {
            stroke: C.axis,
            grid: { stroke: C.grid, width: 1 },
            font: "11px " + MONO,
          },
        ],
      },
      [[], []],
      histEl,
    );

    this.observe(fpsEl, this.fps);
    this.observe(sysEl, this.sys);
    this.observe(histEl, this.hist);
  }

  private observe(el: HTMLElement, chart: uPlot) {
    const fit = () => {
      const w = el.clientWidth;
      if (w) chart.setSize({ width: w, height: el.clientHeight || 196 });
    };
    new ResizeObserver(fit).observe(el);
    requestAnimationFrame(fit);
  }

  reset() {
    this.t = [];
    this.avg = [];
    this.p90 = [];
    this.p99 = [];
    this.cpu = [];
    this.gpu = [];
    this.temp = [];
    this.fps.setData([[], [], [], []]);
    this.sys.setData([[], [], [], []]);
    this.hist.setData([[], []]);
  }

  /** Load a whole session at once (arrays already built). */
  load(
    t: number[],
    avg: (number | null)[],
    p90: (number | null)[],
    p99: (number | null)[],
    cpu: (number | null)[],
    gpu: (number | null)[],
    temp: (number | null)[],
    hist: HistBucket[],
  ) {
    this.t = t;
    this.avg = avg;
    this.p90 = p90;
    this.p99 = p99;
    this.cpu = cpu;
    this.gpu = gpu;
    this.temp = temp;
    this.fps.setData([this.t, this.avg, this.p90, this.p99]);
    this.sys.setData([this.t, this.cpu, this.gpu, this.temp]);
    this.setHistogram(hist);
  }

  pushFrame(
    tSec: number,
    avg: number | null,
    p90: number | null,
    p99: number | null,
  ) {
    this.t.push(tSec);
    this.avg.push(avg);
    this.p90.push(p90);
    this.p99.push(p99);
    this.fps.setData([this.t, this.avg, this.p90, this.p99]);
    // keep the sys x-axis aligned even if a system value is missing
    while (this.cpu.length < this.t.length) this.cpu.push(null);
    while (this.gpu.length < this.t.length) this.gpu.push(null);
    while (this.temp.length < this.t.length) this.temp.push(null);
    this.sys.setData([this.t, this.cpu, this.gpu, this.temp]);
  }

  pushSystem(cpu: number | null, gpu: number | null, temp: number | null) {
    // align to the latest frame timestamp bucket
    const i = this.t.length - 1;
    if (i < 0) return;
    this.cpu[i] = cpu;
    this.gpu[i] = gpu;
    this.temp[i] = temp;
    this.sys.setData([this.t, this.cpu, this.gpu, this.temp]);
  }

  setHistogram(buckets: HistBucket[]) {
    const nonEmptyMax = buckets.reduce(
      (m, b, i) => (b.count > 0 ? i : m),
      0,
    );
    const shown = buckets.slice(0, Math.min(buckets.length, nonEmptyMax + 3));
    const xs = shown.map((_, i) => i);
    const ys = shown.map((b) => b.count);
    (this.hist as any)._bucketMs = shown.map((b) => b.ms);
    this.hist.setData([xs, ys]);
  }
}
