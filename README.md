# FrameScope

**An open, non-root Android game frame-rate profiler built on SurfaceFlinger `timestats` — a lightweight PerfDog alternative.**

FrameScope is a small desktop app (Tauri v2 + Rust) that captures per-game frame
statistics over plain `adb`, with no root and no on-device agent. It targets the
gap left by the older tool generation: `dumpsys SurfaceFlinger --latency` returns
only placeholder timestamps on Android 15/16, and `gfxinfo` has no data for
`SurfaceView`/`BLAST` game surfaces. Google's own game-optimization docs point at
`--timestats` as the supported path, and FrameScope wraps it in a real GUI.

![icon](src-tauri/icons/128x128.png)

## Features

- **Device & app pickers** — lists `adb` devices and third-party packages, with
  one-click "use the foreground app".
- **Automatic game-surface detection** — finds the busiest `SurfaceView`/`BLAST`
  layer for the selected package (or matches by package / whole display).
- **Live frame metrics** — Avg FPS, **P50 / P90 / 1% Low (P99)**, **Var(FPS)**,
  and the panel **refresh / render rate**, derived from the per-layer
  present-to-present histogram, updated every 0.5–2 s.
- **Jank, two ways** —
  - *Approximate* jank/big-jank/stutter from the frame-time histogram
    (`>84 ms` / `>125 ms` buckets), and
  - *Precise* **janky-frame %** straight from SurfaceFlinger's built-in
    FrameTimeline payload (`jankyFrames / totalTimelineFrames`, Android 12+).
- **Frame-time distribution chart** — the native histogram PerfDog doesn't show.
- **Extended system metrics (non-root)** — process CPU % + per-cluster
  **CPU frequency** and PerfDog-style **normalised CPU %**, **GPU busy/clock**
  (Adreno/Mali sysfs where exposed; frequency-only on Tensor), memory PSS,
  CPU temperature (thermalservice `TYPE_CPU`), battery temperature & level,
  current/voltage/power, and device-wide **network throughput**.
- **Session recording** — every capture is stored in SQLite; review past
  sessions, **export CSV**, or generate a **self-contained HTML report**
  (summary table, charts, energy in mWh — offline, print-friendly).
- **Device connect built in** — USB-debugging walkthrough, Android 11+
  **QR-code pairing**, and manual wireless pair/connect.
- **Tiny footprint** — Tauri v2 shell, ~70 KB JS frontend, `uPlot` charts.

## Metric definitions

| Metric | Source | Method |
| --- | --- | --- |
| **Avg FPS** | per-layer `averageFPS` | reported directly by SurfaceFlinger |
| **P50 / P90 / 1% Low (P99)** | `present2present` histogram | cumulative distribution → frame time at the percentile → `1000 / ms` ([Google's method](https://developer.android.com/games/optimize/framerate)) |
| **Var(FPS)** | window series | std-dev of per-window average FPS |
| **Refresh / render rate** | `displayRefreshRate` / `renderRate` | reported per timeline group |
| **Jank (approx)** | histogram | frames with interval `> 84 ms` (2 film frames) |
| **BigJank (approx)** | histogram | frames with interval `> 125 ms` (3 film frames) |
| **Stutter % (approx)** | histogram | long-frame time ÷ total frame time |
| **Janky %** | FrameTimeline payload | `jankyFrames / totalTimelineFrames` |
| **Dropped** | per-layer `droppedFrames` | reported directly |
| **CPU % / freq / norm** | `/proc` + cpufreq `policy*` | jiffy delta; core-weighted cluster freq; `usage × cur/max` |
| **GPU busy / clock** | kgsl / `gpu_busy` / devfreq | vendor sysfs, best-effort (freq-only on Tensor) |
| **Battery temp / level** | `power_supply/battery` | `temp` (deci-°C) + `capacity` |
| **Network ↓/↑** | `/proc/net/dev` | wlan+cellular byte-counter delta per window (device-wide) |
| **Energy (report)** | power × time | ∫ power dt over the session, in mWh |

> **Honest scope:** timestats gives *distributions*, not per-frame timelines, so
> the `>84 ms`/`>125 ms` jank figures are approximations of PerfDog's
> "prev-3-frame-average × 2" rule. The **Janky %** tile uses SurfaceFlinger's own
> per-frame classification and is the more faithful number. PerfDog's proprietary
> *Smooth* / *FPower* formulas are not reproduced.

## How the capture works

```
start:  adb shell dumpsys SurfaceFlinger --timestats -enable -clear
tick:   adb shell dumpsys SurfaceFlinger --timestats -dump -clear   (windowed)
stop:   adb shell dumpsys SurfaceFlinger --timestats -disable
```

Each tick dumps the accumulated stats for the window and clears them for the next,
so every sample is one interval's worth of frames. The Rust backend parses the
text, selects the target layer, computes the metrics above, stores the sample, and
emits it to the UI.

## Architecture

```
┌─ src/ (TypeScript, Vite) ──────────────┐   invoke / events   ┌─ src-tauri/ (Rust) ─────────┐
│  main.ts   UI + live wiring            │ <─────────────────> │  commands.rs  Tauri commands │
│  charts.ts uPlot real-time charts      │                     │  sampler.rs   capture thread │
│  api.ts    typed command wrappers      │                     │  timestats.rs parser+metrics │
└────────────────────────────────────────┘                     │  metrics.rs   CPU/mem/temp/pw │
                                                                │  adb.rs       adb wrapper    │
                                                                │  session.rs   SQLite store   │
                                                                └──────────────────────────────┘
```

## Requirements

- **Android platform-tools** (`adb`). FrameScope auto-detects it in
  `ANDROID_HOME`/`ANDROID_SDK_ROOT`, the standard SDK locations, or `PATH`.
  Override with the `FRAMESCOPE_ADB` env var.
- A device or emulator with **USB debugging** enabled (Android 12+ recommended for
  the FrameTimeline jank payload).
- For dev builds: Rust (stable), Node 18+, and pnpm.

## Development

```bash
pnpm install
pnpm tauri dev      # run with hot-reload
pnpm tauri build    # produce a distributable bundle
```

Run the Rust unit tests (timestats parser) with:

```bash
cd src-tauri && cargo test
```

## Roadmap

- **v2:** Perfetto FrameTimeline as a second data source for exact per-frame Jank
  and FTime curves; Pixel **ODPM** per-rail power (CPU/GPU/display); session
  markers/annotations.
- Bundle `adb` as a Tauri sidecar so no SDK install is required.

## Fonts

The UI self-hosts two variable fonts (latin subset, bundled in
`src/fonts/`, no network at runtime), both under the SIL Open Font License:

- **Google Sans Flex** — interface text
- **JetBrains Mono** — all numerals and data

## License

MIT — see [LICENSE](LICENSE). Bundled fonts are OFL-licensed (see above).

## Acknowledgements

Built from a research report on the `timestats`-based profiling approach; metric
definitions cross-checked against Google's Android game-optimization docs, the
Perfetto FrameTimeline docs, and PerfDog/Huawei GPM's public jank definitions.
