import uPlot from "uplot";
import "uplot/dist/uPlot.min.css";
import type { HistBucket } from "./api";

// Palette (kept in sync with styles.css)
const C = {
  grid: "rgba(255,255,255,0.05)",
  axis: "#9aa2c4",
  avg: "#c0c1ff",
  p90: "#4edea3",
  p99: "#ff8fa3",
  cpu: "#4edea3",
  temp: "#f5c46b",
  bar: "#c0c1ff",
  barTail: "#ff8fa3",
};

/** Vertical gradient fill (top → transparent) bound to a series colour. */
function areaFill(hex: string): (u: uPlot) => CanvasGradient {
  return (u: uPlot) => {
    const { ctx } = u;
    // uPlot calls the fill accessor once before bbox is populated ({}), so
    // guard against undefined top/height to avoid a non-finite gradient.
    const top = u.bbox.top || 0;
    const height = u.bbox.height || ctx.canvas.height || 200;
    const grad = ctx.createLinearGradient(0, top, 0, top + height);
    grad.addColorStop(0, hex + "4d");
    grad.addColorStop(1, hex + "00");
    return grad;
  };
}

function baseAxes(): uPlot.Axis[] {
  const font = "11px ui-monospace, SFMono-Regular, Menlo, monospace";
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
    legend: { show: true, live: true },
    scales: { x: { time: false } },
    series,
    axes,
  };
  return new uPlot(opts, [[]], el);
}

/** Line series helper. */
function line(label: string, stroke: string, scale = "y"): uPlot.Series {
  return {
    label,
    stroke,
    width: 2,
    scale,
    points: { show: false },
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
  private temp: (number | null)[] = [];

  constructor(fpsEl: HTMLElement, sysEl: HTMLElement, histEl: HTMLElement) {
    this.fps = makeChart(
      fpsEl,
      [
        {},
        { ...line("Avg", C.avg), width: 2.5, fill: areaFill(C.avg) },
        line("P90", C.p90),
        line("1% Low", C.p99),
      ],
      [
        ...baseAxes(),
        { stroke: C.axis, grid: { stroke: C.grid, width: 1 }, font: "11px ui-monospace, monospace" },
      ],
    );

    this.sys = makeChart(
      sysEl,
      [
        {},
        { ...line("CPU %", C.cpu, "cpu"), fill: areaFill(C.cpu) },
        line("Temp °C", C.temp, "temp"),
      ],
      [
        ...baseAxes(),
        { scale: "cpu", stroke: C.cpu, grid: { stroke: C.grid, width: 1 }, font: "11px ui-monospace, monospace" },
        { scale: "temp", stroke: C.temp, side: 1, grid: { show: false }, font: "11px ui-monospace, monospace" },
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
            fill: areaFill(C.bar),
            paths: uPlot.paths.bars!({ size: [0.9, 100] }),
            points: { show: false },
          },
        ],
        axes: [
          {
            stroke: C.axis,
            grid: { show: false },
            font: "10px ui-monospace, monospace",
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
            font: "11px ui-monospace, monospace",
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
    const ro = new ResizeObserver(() => {
      chart.setSize({ width: el.clientWidth, height: el.clientHeight });
    });
    ro.observe(el);
  }

  reset() {
    this.t = [];
    this.avg = [];
    this.p90 = [];
    this.p99 = [];
    this.cpu = [];
    this.temp = [];
    this.fps.setData([[], [], [], []]);
    this.sys.setData([[], [], []]);
    this.hist.setData([[], []]);
  }

  /** Load a whole session at once (arrays already built). */
  load(
    t: number[],
    avg: (number | null)[],
    p90: (number | null)[],
    p99: (number | null)[],
    cpu: (number | null)[],
    temp: (number | null)[],
    hist: HistBucket[],
  ) {
    this.t = t;
    this.avg = avg;
    this.p90 = p90;
    this.p99 = p99;
    this.cpu = cpu;
    this.temp = temp;
    this.fps.setData([this.t, this.avg, this.p90, this.p99]);
    this.sys.setData([this.t, this.cpu, this.temp]);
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
    while (this.temp.length < this.t.length) this.temp.push(null);
    this.sys.setData([this.t, this.cpu, this.temp]);
  }

  pushSystem(cpu: number | null, temp: number | null) {
    // align to the latest frame timestamp bucket
    const i = this.t.length - 1;
    if (i < 0) return;
    this.cpu[i] = cpu;
    this.temp[i] = temp;
    this.sys.setData([this.t, this.cpu, this.temp]);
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
