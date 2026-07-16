//! Parser and metric derivation for `dumpsys SurfaceFlinger --timestats`.
//!
//! The dump has three parts:
//!   1. a global "Legacy stats" block (present-to-present histogram, etc.),
//!   2. a "Global aggregated jank payload (Timeline stats)" block, and
//!   3. one block per layer, each with `layerName`, `averageFPS`,
//!      per-layer FrameTimeline jank counts, and several histograms.
//!
//! Histograms are printed on a single line as `"<ms>ms=<count> ..."` with
//! non-uniform bucket widths (1 ms early, widening to 50 ms in the tail).

use crate::model::{FrameMetrics, HistBucket};

#[derive(Clone, Debug, Default)]
pub struct Histogram {
    /// Buckets in ascending `ms` order, exactly as printed.
    pub buckets: Vec<HistBucket>,
}

impl Histogram {
    pub fn total(&self) -> u64 {
        self.buckets.iter().map(|b| b.count).sum()
    }

    /// Frame-time (ms) at cumulative percentile `p` (0.0..=1.0).
    pub fn percentile_ms(&self, p: f64) -> f64 {
        let total = self.total();
        if total == 0 {
            return 0.0;
        }
        let target = (p * total as f64).ceil() as u64;
        let mut cum = 0u64;
        for b in &self.buckets {
            cum += b.count;
            if cum >= target {
                return b.ms.max(1) as f64;
            }
        }
        self.buckets
            .last()
            .map(|b| b.ms.max(1) as f64)
            .unwrap_or(0.0)
    }

    /// Number of frames whose bucket lower bound is >= `ms`.
    pub fn count_ge(&self, ms: u32) -> u64 {
        self.buckets
            .iter()
            .filter(|b| b.ms >= ms)
            .map(|b| b.count)
            .sum()
    }

    /// Sum of `bucket_ms * count` for buckets with lower bound >= `min_ms`.
    pub fn weighted_time_ms(&self, min_ms: u32) -> f64 {
        self.buckets
            .iter()
            .filter(|b| b.ms >= min_ms)
            .map(|b| b.ms as f64 * b.count as f64)
            .sum()
    }

    /// Mean frame time (ms) across all buckets.
    pub fn mean_ms(&self) -> f64 {
        let total = self.total();
        if total == 0 {
            return 0.0;
        }
        self.weighted_time_ms(0) / total as f64
    }
}

#[derive(Clone, Debug)]
pub struct LayerStats {
    pub layer_name: String,
    pub package_name: String,
    /// Owning app UID (parsed for completeness; not yet surfaced in the UI).
    #[allow(dead_code)]
    pub uid: Option<i64>,
    pub total_frames: u64,
    pub dropped_frames: u64,
    pub average_fps: f64,
    pub present2present: Histogram,
    pub timeline_total: u64,
    pub janky_frames: u64,
    /// From the `displayRefreshRate = N fps` / `renderRate = N fps` lines
    /// heading this layer's timeline group.
    pub display_refresh_hz: Option<f64>,
    pub render_hz: Option<f64>,
}

#[derive(Clone, Debug, Default)]
pub struct Parsed {
    pub layers: Vec<LayerStats>,
    pub global_timeline_total: u64,
    pub global_janky_frames: u64,
    pub global_present: Option<Histogram>,
    pub global_refresh_hz: Option<f64>,
    pub global_render_hz: Option<f64>,
}

// ---- small field helpers ----

/// `"jankyFrames = 245"` with key `"jankyFrames"` -> `Some(245)`.
fn field_u64(line: &str, key: &str) -> Option<u64> {
    let rest = line.strip_prefix(key)?.trim_start();
    let rest = rest.strip_prefix('=')?.trim_start();
    let digits: String = rest.chars().take_while(|c| c.is_ascii_digit()).collect();
    digits.parse().ok()
}

fn field_i64(line: &str, key: &str) -> Option<i64> {
    field_u64(line, key).map(|v| v as i64)
}

fn field_f64(line: &str, key: &str) -> Option<f64> {
    let rest = line.strip_prefix(key)?.trim_start();
    let rest = rest.strip_prefix('=')?.trim_start();
    let num: String = rest
        .chars()
        .take_while(|c| c.is_ascii_digit() || *c == '.' || *c == '-')
        .collect();
    num.parse().ok()
}

fn parse_histogram(line: &str) -> Histogram {
    let mut buckets = Vec::new();
    for tok in line.split_whitespace() {
        if let Some((ms_part, count_part)) = tok.split_once('=') {
            let ms = ms_part.trim_end_matches("ms").parse::<u32>().ok();
            let count = count_part.parse::<u64>().ok();
            if let (Some(ms), Some(count)) = (ms, count) {
                buckets.push(HistBucket { ms, count });
            }
        }
    }
    Histogram { buckets }
}

/// Extract a package name from a layer name such as
/// `VRI-com.pkg/com.pkg.Main#455` or `SurfaceView[com.pkg/Activity]@0(BLAST)`.
pub fn package_from_layer(name: &str) -> String {
    let mut s = name;
    if let Some(open) = s.find('[') {
        if let Some(close_rel) = s[open + 1..].find(']') {
            s = &s[open + 1..open + 1 + close_rel];
        }
    }
    let before = s.split('/').next().unwrap_or(s);
    let token = before
        .rsplit(|c: char| c == '-' || c == ' ')
        .next()
        .unwrap_or(before);
    token.trim().to_string()
}

pub fn parse(dump: &str) -> Parsed {
    let lines: Vec<&str> = dump.lines().collect();
    let mut out = Parsed::default();

    let first_layer = lines
        .iter()
        .position(|l| l.trim_start().starts_with("layerName ="));
    let global_end = first_layer.unwrap_or(lines.len());

    // ---- global region ----
    {
        let mut got_jank = false;
        let mut i = 0;
        while i < global_end {
            let t = lines[i].trim();
            if !got_jank {
                if let Some(v) = field_u64(t, "totalTimelineFrames") {
                    out.global_timeline_total = v;
                }
                if let Some(v) = field_u64(t, "jankyFrames") {
                    out.global_janky_frames = v;
                    got_jank = true;
                }
            }
            if out.global_refresh_hz.is_none() {
                if let Some(v) = field_f64(t, "displayRefreshRate") {
                    out.global_refresh_hz = Some(v);
                }
            }
            if out.global_render_hz.is_none() {
                if let Some(v) = field_f64(t, "renderRate") {
                    out.global_render_hz = Some(v);
                }
            }
            if t.starts_with("presentToPresent histogram is as below:") && i + 1 < global_end {
                out.global_present = Some(parse_histogram(lines[i + 1]));
            }
            i += 1;
        }
    }

    // ---- per-layer blocks ----
    if first_layer.is_some() {
        let starts: Vec<usize> = (0..lines.len())
            .filter(|&i| lines[i].trim_start().starts_with("layerName ="))
            .collect();
        for (k, &s) in starts.iter().enumerate() {
            let end = if k + 1 < starts.len() {
                starts[k + 1]
            } else {
                lines.len()
            };
            let layer_name = lines[s]
                .trim()
                .strip_prefix("layerName =")
                .map(|x| x.trim().to_string())
                .unwrap_or_default();

            // uid and the refresh/render-rate group header appear a few lines
            // *before* layerName
            let mut uid = None;
            let mut refresh_hz = None;
            let mut render_hz = None;
            for b in 1..=8usize {
                if s < b {
                    break;
                }
                let prev = lines[s - b].trim();
                if uid.is_none() {
                    if let Some(v) = field_i64(prev, "uid") {
                        uid = Some(v);
                    }
                }
                if refresh_hz.is_none() {
                    if let Some(v) = field_f64(prev, "displayRefreshRate") {
                        refresh_hz = Some(v);
                    }
                }
                if render_hz.is_none() {
                    if let Some(v) = field_f64(prev, "renderRate") {
                        render_hz = Some(v);
                    }
                }
            }

            let mut pkg = String::new();
            let mut total_frames = 0u64;
            let mut dropped_frames = 0u64;
            let mut average_fps = 0.0f64;
            let mut present = Histogram::default();
            let mut tl_total = 0u64;
            let mut janky = 0u64;
            let mut got_jank = false;

            let mut i = s;
            while i < end {
                let t = lines[i].trim();
                if let Some(v) = t.strip_prefix("packageName =") {
                    if pkg.is_empty() {
                        pkg = v.trim().to_string();
                    }
                }
                if let Some(v) = field_u64(t, "totalFrames") {
                    total_frames = v;
                }
                if let Some(v) = field_u64(t, "droppedFrames") {
                    dropped_frames = v;
                }
                if let Some(v) = field_f64(t, "averageFPS") {
                    average_fps = v;
                }
                if !got_jank {
                    if let Some(v) = field_u64(t, "totalTimelineFrames") {
                        tl_total = v;
                    }
                    if let Some(v) = field_u64(t, "jankyFrames") {
                        janky = v;
                        got_jank = true;
                    }
                }
                if t.starts_with("present2present histogram is as below:") && i + 1 < end {
                    present = parse_histogram(lines[i + 1]);
                }
                i += 1;
            }

            if pkg.is_empty() {
                pkg = package_from_layer(&layer_name);
            }

            out.layers.push(LayerStats {
                layer_name,
                package_name: pkg,
                uid,
                total_frames,
                dropped_frames,
                average_fps,
                present2present: present,
                timeline_total: tl_total,
                janky_frames: janky,
                display_refresh_hz: refresh_hz,
                render_hz,
            });
        }
    }

    out
}

fn is_game_layer(l: &LayerStats) -> bool {
    let n = &l.layer_name;
    n.contains("SurfaceView")
        || n.contains("BLAST")
        || n.contains("GLSurfaceView")
        || n.contains("SurfaceTexture")
}

fn layer_matches_package(l: &LayerStats, package: &str) -> bool {
    if package.is_empty() {
        return false;
    }
    l.package_name == package || l.layer_name.contains(package)
}

/// Choose the layer to report on given the selected package and mode.
pub fn select_layer<'a>(parsed: &'a Parsed, package: &str, mode: &str) -> Option<&'a LayerStats> {
    match mode {
        "global" => None,
        "package" => parsed
            .layers
            .iter()
            .filter(|l| layer_matches_package(l, package))
            .max_by_key(|l| l.total_frames),
        _ => {
            // auto: prefer a game surface for the package, then any layer for
            // the package, then the busiest game surface on the device.
            let pkg_layers: Vec<&LayerStats> = parsed
                .layers
                .iter()
                .filter(|l| layer_matches_package(l, package))
                .collect();
            if let Some(g) = pkg_layers
                .iter()
                .copied()
                .filter(|l| is_game_layer(l))
                .max_by_key(|l| l.total_frames)
            {
                return Some(g);
            }
            if let Some(a) = pkg_layers.iter().copied().max_by_key(|l| l.total_frames) {
                return Some(a);
            }
            parsed
                .layers
                .iter()
                .filter(|l| is_game_layer(l))
                .max_by_key(|l| l.total_frames)
        }
    }
}

/// Derive frame metrics from a layer's present-to-present histogram plus its
/// FrameTimeline jank counts.
pub fn metrics_from_layer(l: &LayerStats) -> FrameMetrics {
    metrics_from_parts(
        l.average_fps,
        l.total_frames,
        l.dropped_frames,
        &l.present2present,
        l.timeline_total,
        l.janky_frames,
        l.display_refresh_hz,
        l.render_hz,
    )
}

/// Derive frame metrics for whole-display mode from global stats.
pub fn metrics_from_global(p: &Parsed) -> Option<FrameMetrics> {
    let hist = p.global_present.as_ref()?;
    if hist.total() == 0 {
        return None;
    }
    let mean = hist.mean_ms();
    let avg_fps = if mean > 0.0 { 1000.0 / mean } else { 0.0 };
    Some(metrics_from_parts(
        avg_fps,
        hist.total(),
        0,
        hist,
        p.global_timeline_total,
        p.global_janky_frames,
        p.global_refresh_hz,
        p.global_render_hz,
    ))
}

#[allow(clippy::too_many_arguments)]
fn metrics_from_parts(
    avg_fps: f64,
    total_frames: u64,
    dropped_frames: u64,
    hist: &Histogram,
    timeline_total: u64,
    janky_frames: u64,
    display_refresh_hz: Option<f64>,
    render_hz: Option<f64>,
) -> FrameMetrics {
    let ft_p50 = hist.percentile_ms(0.50);
    let ft_p90 = hist.percentile_ms(0.90);
    let ft_p99 = hist.percentile_ms(0.99);
    let fps_p50 = if ft_p50 > 0.0 { 1000.0 / ft_p50 } else { 0.0 };
    let fps_p90 = if ft_p90 > 0.0 { 1000.0 / ft_p90 } else { 0.0 };
    let fps_p99 = if ft_p99 > 0.0 { 1000.0 / ft_p99 } else { 0.0 };
    let total_time = hist.weighted_time_ms(0);
    let jank_time = hist.weighted_time_ms(84);
    let stutter_pct = if total_time > 0.0 {
        jank_time / total_time * 100.0
    } else {
        0.0
    };
    let janky_pct = if timeline_total > 0 {
        janky_frames as f64 / timeline_total as f64 * 100.0
    } else {
        0.0
    };
    FrameMetrics {
        avg_fps,
        fps_p90,
        fps_p99,
        frametime_p90_ms: ft_p90,
        frametime_p99_ms: ft_p99,
        total_frames,
        dropped_frames,
        jank_count: hist.count_ge(84),
        big_jank_count: hist.count_ge(125),
        stutter_pct,
        janky_frames,
        timeline_total,
        janky_pct,
        fps_p50,
        display_refresh_hz,
        render_hz,
        histogram: hist.buckets.clone(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = "\
SurfaceFlinger TimeStats:
Legacy stats are as follows:
totalFrames = 366
missedFrames = 90
presentToPresent histogram is as below:
0ms=1 16ms=200 17ms=100 33ms=40 84ms=3 125ms=2 300ms=1

Global aggregated jank payload (Timeline stats):
totalTimelineFrames = 369
jankyFrames = 245
sfLongCpuJankyFrames = 52

displayRefreshRate = 60 fps
renderRate = 60 fps
uid = 10235
layerName = SurfaceView[com.example.game/com.example.game.Main]@0(BLAST)#1
packageName =
gameMode = Unsupported
totalFrames = 300
droppedFrames = 5
Jank payload for this layer:
totalTimelineFrames = 300
jankyFrames = 60
sfLongCpuJankyFrames = 10
averageFPS = 58.5
present2present histogram is as below:
0ms=0 16ms=250 17ms=30 33ms=15 84ms=3 125ms=1 300ms=1
latch2present histogram is as below:
0ms=0 16ms=1
";

    #[test]
    fn parses_layer_and_package() {
        let p = parse(SAMPLE);
        assert_eq!(p.global_timeline_total, 369);
        assert_eq!(p.global_janky_frames, 245);
        assert_eq!(p.layers.len(), 1);
        let l = &p.layers[0];
        assert_eq!(l.package_name, "com.example.game");
        assert_eq!(l.total_frames, 300);
        assert_eq!(l.dropped_frames, 5);
        assert_eq!(l.timeline_total, 300);
        assert_eq!(l.janky_frames, 60);
        assert!((l.average_fps - 58.5).abs() < 1e-6);
        // present2present total = 250+30+15+3+1+1 = 300
        assert_eq!(l.present2present.total(), 300);
        // refresh/render rates from the group header above layerName
        assert_eq!(l.display_refresh_hz, Some(60.0));
        assert_eq!(l.render_hz, Some(60.0));
    }

    #[test]
    fn computes_metrics() {
        let p = parse(SAMPLE);
        let m = metrics_from_layer(&p.layers[0]);
        // jank: buckets >=84ms -> 3+1+1 = 5; big-jank >=125 -> 1+1 = 2
        assert_eq!(m.jank_count, 5);
        assert_eq!(m.big_jank_count, 2);
        assert!(m.janky_pct > 19.9 && m.janky_pct < 20.1); // 60/300
        assert!(m.fps_p99 > 0.0 && m.fps_p99 <= m.fps_p90);
        // median bucket is 16ms -> 62.5 fps, and P50 >= P90 >= P99
        assert!((m.fps_p50 - 62.5).abs() < 1e-6);
        assert!(m.fps_p50 >= m.fps_p90 && m.fps_p90 >= m.fps_p99);
        assert_eq!(m.display_refresh_hz, Some(60.0));
    }

    #[test]
    fn selects_game_layer_by_package() {
        let p = parse(SAMPLE);
        let l = select_layer(&p, "com.example.game", "auto").unwrap();
        assert!(l.layer_name.contains("SurfaceView"));
    }
}
