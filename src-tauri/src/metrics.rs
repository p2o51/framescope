//! Non-root extended device metrics collected over adb: process CPU%, memory
//! PSS, thermal, and battery current/voltage. Everything degrades gracefully
//! to `None` when a source is unavailable (e.g. an emulator with no battery).

use crate::adb;
use crate::model::MetricToggles;

/// Carries the previous CPU jiffy readings so we can compute a delta each tick.
#[derive(Default)]
pub struct CpuState {
    proc_prev: Option<u64>,
    total_prev: Option<u64>,
}

pub struct SystemSample {
    pub cpu_pct: Option<f64>,
    pub mem_pss_mb: Option<f64>,
    pub temp_c: Option<f64>,
    pub current_ma: Option<f64>,
    pub voltage_v: Option<f64>,
    pub power_mw: Option<f64>,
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
    };

    // CPU + battery share a single adb round-trip.
    if toggles.cpu || toggles.power {
        if let Ok(out) = adb::shell(serial, &combined_cmd(package)) {
            let parsed = parse_combined(&out);
            if toggles.cpu {
                s.cpu_pct = compute_cpu(cpu_state, parsed.proc_jiffies, parsed.total_jiffies);
            }
            if toggles.power {
                s.current_ma = parsed.current_ua.map(|v| v as f64 / 1000.0);
                s.voltage_v = parsed.voltage_uv.map(|v| v as f64 / 1_000_000.0);
                if let (Some(i), Some(v)) = (s.current_ma, s.voltage_v) {
                    s.power_mw = Some(i.abs() * v);
                }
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
    // Emit key=value lines that are cheap to parse. /proc/<pid>/stat is a single
    // line; the aggregate `cpu` line and per-cpu count come from /proc/stat.
    format!(
        "pid=$(pidof {pkg} 2>/dev/null | tr ' ' '\\n' | head -1); \
         echo \"PID=$pid\"; \
         if [ -n \"$pid\" ]; then echo \"STAT=$(cat /proc/$pid/stat 2>/dev/null)\"; fi; \
         echo \"AGG=$(head -1 /proc/stat)\"; \
         echo \"CUR=$(cat /sys/class/power_supply/battery/current_now 2>/dev/null)\"; \
         echo \"VOL=$(cat /sys/class/power_supply/battery/voltage_now 2>/dev/null)\"",
        pkg = package
    )
}

#[derive(Default)]
struct Combined {
    proc_jiffies: Option<u64>,
    total_jiffies: Option<u64>,
    current_ua: Option<i64>,
    voltage_uv: Option<i64>,
}

fn parse_combined(out: &str) -> Combined {
    let mut c = Combined::default();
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
        }
    }
    c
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
    let mut cpu_temp: Option<f64> = None;
    let mut max_temp: Option<f64> = None;
    for line in out.lines() {
        if let Some(v) = extract_after(line, "mValue=") {
            if let Ok(val) = v.parse::<f64>() {
                if val > 0.0 && val < 150.0 {
                    max_temp = Some(max_temp.map_or(val, |m: f64| m.max(val)));
                    let upper = line.to_uppercase();
                    if upper.contains("CPU") {
                        cpu_temp = Some(cpu_temp.map_or(val, |m: f64| m.max(val)));
                    }
                }
            }
        }
    }
    cpu_temp.or(max_temp)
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
