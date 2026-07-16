//! Non-root extended device metrics collected over adb: process CPU%, memory
//! PSS, thermal, and battery current/voltage. Everything degrades gracefully
//! to `None` when a source is unavailable (e.g. an emulator with no battery).

use crate::adb;
use crate::model::MetricToggles;

/// Carries previous cumulative readings (CPU jiffies, network byte counters)
/// so we can compute deltas each tick.
#[derive(Default)]
pub struct CpuState {
    proc_prev: Option<u64>,
    total_prev: Option<u64>,
    net_rx_prev: Option<u64>,
    net_tx_prev: Option<u64>,
    net_t_prev: Option<std::time::Instant>,
}

pub struct SystemSample {
    pub cpu_pct: Option<f64>,
    pub mem_pss_mb: Option<f64>,
    pub temp_c: Option<f64>,
    pub current_ma: Option<f64>,
    pub voltage_v: Option<f64>,
    pub power_mw: Option<f64>,
    pub cpu_freq_mhz: Option<f64>,
    pub cpu_norm_pct: Option<f64>,
    pub gpu_pct: Option<f64>,
    pub gpu_freq_mhz: Option<f64>,
    pub batt_temp_c: Option<f64>,
    pub batt_level: Option<f64>,
    pub net_rx_kbps: Option<f64>,
    pub net_tx_kbps: Option<f64>,
}

impl CpuState {
    pub fn new() -> Self {
        Self::default()
    }
}

/// Collect the enabled extended metrics for `package` on `serial`.
pub fn collect(
    serial: &str,
    package: &str,
    toggles: &MetricToggles,
    cpu_state: &mut CpuState,
) -> SystemSample {
    let mut s = SystemSample {
        cpu_pct: None,
        mem_pss_mb: None,
        temp_c: None,
        current_ma: None,
        voltage_v: None,
        power_mw: None,
        cpu_freq_mhz: None,
        cpu_norm_pct: None,
        gpu_pct: None,
        gpu_freq_mhz: None,
        batt_temp_c: None,
        batt_level: None,
        net_rx_kbps: None,
        net_tx_kbps: None,
    };

    // CPU, GPU, battery and network counters share a single adb round-trip.
    if toggles.cpu || toggles.power || toggles.net {
        if let Ok(out) = adb::shell(serial, &combined_cmd(package)) {
            let parsed = parse_combined(&out);
            if toggles.cpu {
                s.cpu_pct = compute_cpu(cpu_state, parsed.proc_jiffies, parsed.total_jiffies);
                if let Some((cur, max)) = weighted_freq(&parsed.freqs) {
                    s.cpu_freq_mhz = Some(cur / 1000.0); // kHz -> MHz
                    if let Some(pct) = s.cpu_pct {
                        if max > 0.0 {
                            s.cpu_norm_pct = Some(pct * (cur / max));
                        }
                    }
                }
                s.gpu_pct = parsed.gpu_busy_pct;
                s.gpu_freq_mhz = parsed.gpu_freq_hz.map(|hz| hz / 1_000_000.0);
            }
            if toggles.power {
                s.current_ma = parsed.current_ua.map(|v| v as f64 / 1000.0);
                s.voltage_v = parsed.voltage_uv.map(|v| v as f64 / 1_000_000.0);
                if let (Some(i), Some(v)) = (s.current_ma, s.voltage_v) {
                    s.power_mw = Some(i.abs() * v);
                }
                s.batt_temp_c = parsed.batt_temp_deci.map(|v| v as f64 / 10.0);
                s.batt_level = parsed.batt_level.map(|v| v as f64);
            }
            if toggles.net {
                let (rx, tx) = compute_net(cpu_state, parsed.net_rx, parsed.net_tx);
                s.net_rx_kbps = rx;
                s.net_tx_kbps = tx;
            }
        }
    }

    if toggles.mem {
        s.mem_pss_mb = collect_mem_pss(serial, package);
    }
    if toggles.temp {
        s.temp_c = collect_temperature(serial);
    }

    s
}

fn combined_cmd(package: &str) -> String {
    // Emit key=value lines that are cheap to parse. Everything below is a
    // single adb round-trip: process + aggregate jiffies, battery, per-cluster
    // cpufreq, GPU busy/clock (multi-vendor probes), and /proc/net/dev.
    format!(
        "pid=$(pidof {pkg} 2>/dev/null | tr ' ' '\\n' | head -1); \
         echo \"PID=$pid\"; \
         if [ -n \"$pid\" ]; then echo \"STAT=$(cat /proc/$pid/stat 2>/dev/null)\"; fi; \
         echo \"AGG=$(head -1 /proc/stat)\"; \
         echo \"CUR=$(cat /sys/class/power_supply/battery/current_now 2>/dev/null)\"; \
         echo \"VOL=$(cat /sys/class/power_supply/battery/voltage_now 2>/dev/null)\"; \
         echo \"BTMP=$(cat /sys/class/power_supply/battery/temp 2>/dev/null)\"; \
         echo \"BLVL=$(cat /sys/class/power_supply/battery/capacity 2>/dev/null)\"; \
         for p in /sys/devices/system/cpu/cpufreq/policy*; do \
           [ -d \"$p\" ] && echo \"FRQ=$(cat $p/scaling_cur_freq 2>/dev/null):$(cat $p/cpuinfo_max_freq 2>/dev/null):$(cat $p/related_cpus 2>/dev/null | wc -w)\"; \
         done; \
         echo \"GPUP=$(cat /sys/class/kgsl/kgsl-3d0/gpu_busy_percentage 2>/dev/null)\"; \
         echo \"GPUB=$(cat /sys/kernel/gpu/gpu_busy 2>/dev/null)\"; \
         echo \"GPUR=$(cat /sys/class/kgsl/kgsl-3d0/gpubusy 2>/dev/null)\"; \
         echo \"GPUF=$(for f in /sys/class/kgsl/kgsl-3d0/gpuclk /sys/class/devfreq/*gpu*/cur_freq /sys/class/devfreq/*g3d*/cur_freq; do v=$(cat \"$f\" 2>/dev/null); if [ -n \"$v\" ]; then echo \"$v\"; break; fi; done)\"; \
         sed 's/^/NET=/' /proc/net/dev 2>/dev/null",
        pkg = package
    )
}

#[derive(Default)]
struct Combined {
    proc_jiffies: Option<u64>,
    total_jiffies: Option<u64>,
    current_ua: Option<i64>,
    voltage_uv: Option<i64>,
    batt_temp_deci: Option<i64>,
    batt_level: Option<i64>,
    /// Per cpufreq policy: (cur_khz, max_khz, core_count).
    freqs: Vec<(f64, f64, u32)>,
    gpu_busy_pct: Option<f64>,
    gpu_freq_hz: Option<f64>,
    net_rx: Option<u64>,
    net_tx: Option<u64>,
}

/// Interfaces that carry real app traffic (wifi/cellular/emulator ethernet).
/// Qualcomm exposes cellular bytes on BOTH the muxed rmnet_data* netdevs and
/// the underlying aggregation device (rmnet_ipa/mhi/usb); counting both would
/// double the throughput, so the physical aggregators are excluded.
fn is_traffic_iface(name: &str) -> bool {
    if ["rmnet_ipa", "rmnet_mhi", "rmnet_usb"]
        .iter()
        .any(|p| name.starts_with(p))
    {
        return false;
    }
    ["wlan", "rmnet", "ccmni", "eth", "radio", "seth"]
        .iter()
        .any(|p| name.starts_with(p))
}

fn parse_combined(out: &str) -> Combined {
    let mut c = Combined::default();
    let mut net_rx = 0u64;
    let mut net_tx = 0u64;
    let mut net_seen = false;
    for line in out.lines() {
        let line = line.trim();
        if let Some(stat) = line.strip_prefix("STAT=") {
            c.proc_jiffies = proc_jiffies_from_stat(stat);
        } else if let Some(agg) = line.strip_prefix("AGG=") {
            c.total_jiffies = total_jiffies_from_agg(agg);
        } else if let Some(cur) = line.strip_prefix("CUR=") {
            c.current_ua = cur.trim().parse::<i64>().ok();
        } else if let Some(vol) = line.strip_prefix("VOL=") {
            c.voltage_uv = vol.trim().parse::<i64>().ok();
        } else if let Some(v) = line.strip_prefix("BTMP=") {
            c.batt_temp_deci = v.trim().parse::<i64>().ok();
        } else if let Some(v) = line.strip_prefix("BLVL=") {
            c.batt_level = v.trim().parse::<i64>().ok();
        } else if let Some(v) = line.strip_prefix("FRQ=") {
            let parts: Vec<&str> = v.trim().split(':').collect();
            if parts.len() == 3 {
                if let (Ok(cur), Ok(max), Ok(n)) = (
                    parts[0].parse::<f64>(),
                    parts[1].parse::<f64>(),
                    parts[2].parse::<u32>(),
                ) {
                    if cur > 0.0 && max > 0.0 && n > 0 {
                        c.freqs.push((cur, max, n));
                    }
                }
            }
        } else if let Some(v) = line.strip_prefix("GPUP=") {
            if c.gpu_busy_pct.is_none() {
                c.gpu_busy_pct = parse_pct(v);
            }
        } else if let Some(v) = line.strip_prefix("GPUB=") {
            if c.gpu_busy_pct.is_none() {
                c.gpu_busy_pct = parse_pct(v);
            }
        } else if let Some(v) = line.strip_prefix("GPUR=") {
            // Adreno `gpubusy`: "<busy> <total>" cycle counters for the window.
            // "0 0" is a valid reading (GPU power-collapsed) meaning 0% busy.
            if c.gpu_busy_pct.is_none() {
                let nums: Vec<f64> = v
                    .split_whitespace()
                    .filter_map(|t| t.parse::<f64>().ok())
                    .collect();
                if nums.len() == 2 {
                    if nums[1] > 0.0 {
                        c.gpu_busy_pct = Some((nums[0] / nums[1] * 100.0).clamp(0.0, 100.0));
                    } else if nums[0] == 0.0 {
                        c.gpu_busy_pct = Some(0.0);
                    }
                }
            }
        } else if let Some(v) = line.strip_prefix("GPUF=") {
            c.gpu_freq_hz = v.trim().parse::<f64>().ok().filter(|f| *f > 0.0);
        } else if let Some(v) = line.strip_prefix("NET=") {
            // /proc/net/dev data line: "iface: rx_bytes ... (8 cols) tx_bytes ..."
            if let Some((iface, rest)) = v.trim().split_once(':') {
                let iface = iface.trim();
                if is_traffic_iface(iface) {
                    let cols: Vec<u64> = rest
                        .split_whitespace()
                        .filter_map(|t| t.parse::<u64>().ok())
                        .collect();
                    if cols.len() >= 9 {
                        net_rx += cols[0];
                        net_tx += cols[8];
                        net_seen = true;
                    }
                }
            }
        }
    }
    if net_seen {
        c.net_rx = Some(net_rx);
        c.net_tx = Some(net_tx);
    }
    c
}

/// "57", "57 %", "57%", " 57" -> 57.0
fn parse_pct(s: &str) -> Option<f64> {
    let cleaned: String = s
        .trim_start()
        .chars()
        .take_while(|ch| ch.is_ascii_digit() || *ch == '.')
        .collect();
    cleaned.parse::<f64>().ok().filter(|v| (0.0..=100.0).contains(v))
}

/// Core-count-weighted mean of (cur, max) frequencies in kHz.
fn weighted_freq(freqs: &[(f64, f64, u32)]) -> Option<(f64, f64)> {
    if freqs.is_empty() {
        return None;
    }
    let total: f64 = freqs.iter().map(|(_, _, n)| *n as f64).sum();
    if total == 0.0 {
        return None;
    }
    let cur = freqs.iter().map(|(c, _, n)| c * *n as f64).sum::<f64>() / total;
    let max = freqs.iter().map(|(_, m, n)| m * *n as f64).sum::<f64>() / total;
    Some((cur, max))
}

/// Diff cumulative interface byte counters into KB/s for this window.
fn compute_net(
    state: &mut CpuState,
    rx_now: Option<u64>,
    tx_now: Option<u64>,
) -> (Option<f64>, Option<f64>) {
    let now = std::time::Instant::now();
    let (rx, tx) = match (rx_now, tx_now) {
        (Some(r), Some(t)) => (r, t),
        _ => return (None, None),
    };
    let result = match (state.net_rx_prev, state.net_tx_prev, state.net_t_prev) {
        (Some(rp), Some(tp), Some(t0)) => {
            let dt = now.duration_since(t0).as_secs_f64();
            if dt > 0.05 {
                (
                    Some(rx.saturating_sub(rp) as f64 / dt / 1024.0),
                    Some(tx.saturating_sub(tp) as f64 / dt / 1024.0),
                )
            } else {
                (None, None)
            }
        }
        _ => (None, None), // first tick establishes the baseline
    };
    state.net_rx_prev = Some(rx);
    state.net_tx_prev = Some(tx);
    state.net_t_prev = Some(now);
    result
}

/// utime (field 14) + stime (field 15) from /proc/<pid>/stat. The comm field
/// (2) may contain spaces/parens, so we split after the final ')'.
fn proc_jiffies_from_stat(stat: &str) -> Option<u64> {
    let after = stat.rsplit(')').next()?;
    let toks: Vec<&str> = after.split_whitespace().collect();
    // after ')' the tokens start at field 3 (state); utime is field 14 -> idx 11
    let utime: u64 = toks.get(11)?.parse().ok()?;
    let stime: u64 = toks.get(12)?.parse().ok()?;
    Some(utime + stime)
}

/// Sum of all numeric fields on the aggregate `cpu` line of /proc/stat.
fn total_jiffies_from_agg(agg: &str) -> Option<u64> {
    let mut it = agg.split_whitespace();
    let head = it.next()?;
    if !head.starts_with("cpu") {
        return None;
    }
    let sum: u64 = it.filter_map(|t| t.parse::<u64>().ok()).sum();
    if sum == 0 {
        None
    } else {
        Some(sum)
    }
}

fn compute_cpu(state: &mut CpuState, proc_now: Option<u64>, total_now: Option<u64>) -> Option<f64> {
    let (p, t) = (proc_now?, total_now?);
    let result = match (state.proc_prev, state.total_prev) {
        (Some(pp), Some(tp)) if t > tp => {
            let proc_delta = p.saturating_sub(pp) as f64;
            let total_delta = (t - tp) as f64;
            // total_jiffies aggregates all cores; scale to a single-core basis.
            Some((proc_delta / total_delta * 100.0).max(0.0))
        }
        _ => None, // first tick: establish a baseline
    };
    state.proc_prev = Some(p);
    state.total_prev = Some(t);
    result
}

fn collect_mem_pss(serial: &str, package: &str) -> Option<f64> {
    let out = adb::shell(serial, &format!("dumpsys meminfo {package}")).ok()?;
    for line in out.lines() {
        let t = line.trim();
        // Newer format: "TOTAL PSS:   152340   ..."
        if let Some(idx) = t.find("TOTAL PSS:") {
            let rest = &t[idx + "TOTAL PSS:".len()..];
            if let Some(kb) = first_u64(rest) {
                return Some(kb as f64 / 1024.0);
            }
        }
    }
    // Older format: a line beginning with "TOTAL" then the PSS total.
    for line in out.lines() {
        let t = line.trim();
        if t.starts_with("TOTAL ") || t == "TOTAL" {
            if let Some(kb) = first_u64(&t[5..]) {
                return Some(kb as f64 / 1024.0);
            }
        }
    }
    None
}

fn collect_temperature(serial: &str) -> Option<f64> {
    let out = adb::shell(serial, "dumpsys thermalservice").ok()?;
    parse_thermal(&out)
}

/// Prefer TYPE_CPU sensors (`mType=0` — named LITTLE/MID/BIG on Tensor),
/// then CPU-ish names, then the hottest plausible sensor.
fn parse_thermal(out: &str) -> Option<f64> {
    let mut type_cpu: Option<f64> = None;
    let mut named_cpu: Option<f64> = None;
    let mut max_temp: Option<f64> = None;
    for line in out.lines() {
        let val = match extract_after(line, "mValue=").and_then(|v| v.parse::<f64>().ok()) {
            Some(v) if v > 0.0 && v < 150.0 => v,
            _ => continue,
        };
        max_temp = Some(max_temp.map_or(val, |m: f64| m.max(val)));
        if extract_after(line, "mType=") == Some("0") {
            type_cpu = Some(type_cpu.map_or(val, |m: f64| m.max(val)));
        }
        let upper = line.to_uppercase();
        if upper.contains("CPU") || upper.contains("LITTLE") || upper.contains("BIG") {
            named_cpu = Some(named_cpu.map_or(val, |m: f64| m.max(val)));
        }
    }
    type_cpu.or(named_cpu).or(max_temp)
}

// ---- tiny scanning helpers ----

fn first_u64(s: &str) -> Option<u64> {
    let mut digits = String::new();
    for c in s.chars() {
        if c.is_ascii_digit() {
            digits.push(c);
        } else if !digits.is_empty() {
            break;
        }
    }
    digits.parse().ok()
}

/// Return the token following `needle`, stopping at the next `,` or whitespace.
fn extract_after<'a>(line: &'a str, needle: &str) -> Option<&'a str> {
    let idx = line.find(needle)? + needle.len();
    let rest = &line[idx..];
    let end = rest
        .find(|c: char| c == ',' || c == '}' || c.is_whitespace())
        .unwrap_or(rest.len());
    Some(&rest[..end])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_combined_extended() {
        let out = "\
PID=1234
STAT=1234 (com.game) S 1 2 3 4 5 6 7 8 9 10 100 50 0 0 20 0 8 0
AGG=cpu  100 0 200 5000 10 0 5 0 0 0
CUR=302343
VOL=4372000
BTMP=357
BLVL=90
FRQ=422000:2246000:2
FRQ=3052000:3052000:3
GPUP=
GPUB=
GPUR=
GPUF=396000000
NET=Inter-|   Receive
NET= face |bytes    packets
NET=    lo: 999999 10 0 0 0 0 0 0 999999 10 0 0 0 0 0 0
NET= wlan0: 1048576 100 0 0 0 0 0 0 524288 50 0 0 0 0 0 0
NET= rmnet0: 2048 2 0 0 0 0 0 0 1024 1 0 0 0 0 0 0";
        let c = parse_combined(out);
        assert_eq!(c.proc_jiffies, Some(150));
        assert_eq!(c.batt_temp_deci, Some(357));
        assert_eq!(c.batt_level, Some(90));
        assert_eq!(c.freqs.len(), 2);
        assert_eq!(c.gpu_busy_pct, None); // Tensor: no busy source
        assert_eq!(c.gpu_freq_hz, Some(396000000.0));
        // lo is excluded; wlan0 + rmnet0 summed
        assert_eq!(c.net_rx, Some(1048576 + 2048));
        assert_eq!(c.net_tx, Some(524288 + 1024));
    }

    #[test]
    fn gpu_pct_variants() {
        assert_eq!(parse_pct("57"), Some(57.0));
        assert_eq!(parse_pct("57 %"), Some(57.0));
        assert_eq!(parse_pct("57%"), Some(57.0));
        assert_eq!(parse_pct(" 57 %"), Some(57.0));
        assert_eq!(parse_pct(""), None);
        // Adreno busy/total pair
        let c = parse_combined("GPUR=250 1000");
        assert_eq!(c.gpu_busy_pct, Some(25.0));
        // power-collapsed GPU: "0 0" is a valid 0% reading
        let c = parse_combined("GPUR=0 0");
        assert_eq!(c.gpu_busy_pct, Some(0.0));
    }

    #[test]
    fn net_excludes_qualcomm_aggregators() {
        // rmnet_data0 (muxed) and rmnet_ipa0 (aggregator) carry the SAME
        // bytes; only the muxed side may be counted.
        let out = "\
NET= rmnet_data0: 1000 1 0 0 0 0 0 0 500 1 0 0 0 0 0 0
NET= rmnet_ipa0: 1000 1 0 0 0 0 0 0 500 1 0 0 0 0 0 0";
        let c = parse_combined(out);
        assert_eq!(c.net_rx, Some(1000));
        assert_eq!(c.net_tx, Some(500));
    }

    #[test]
    fn weighted_freq_math() {
        // 2 cores @1000/2000 + 2 cores @3000/4000 -> cur 2000, max 3000
        let (cur, max) =
            weighted_freq(&[(1000.0, 2000.0, 2), (3000.0, 4000.0, 2)]).unwrap();
        assert!((cur - 2000.0).abs() < 1e-9);
        assert!((max - 3000.0).abs() < 1e-9);
    }

    #[test]
    fn thermal_prefers_type_cpu() {
        let out = "\
	Temperature{mValue=56.0, mType=-1, mName=thb_hda, mStatus=0}
	Temperature{mValue=51.0, mType=0, mName=LITTLE, mStatus=0}
	Temperature{mValue=48.0, mType=0, mName=BIG, mStatus=0}
	Temperature{mValue=-9485.0, mType=-1, mName=USB-MINUS-CHARGING, mStatus=0}";
        // max of the mType=0 sensors, not the hotter unrelated one
        assert_eq!(parse_thermal(out), Some(51.0));
    }
}
