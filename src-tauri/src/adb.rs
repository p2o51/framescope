//! Thin wrapper around the `adb` executable: locating it, running shell
//! commands, and the handful of non-timestats queries the UI needs.

use crate::model::{DeviceInfo, PackageInfo};
use std::path::PathBuf;
use std::process::Command;

fn adb_bin() -> &'static str {
    if cfg!(windows) {
        "adb.exe"
    } else {
        "adb"
    }
}

fn home_dir() -> Option<PathBuf> {
    std::env::var_os("HOME")
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("USERPROFILE").map(PathBuf::from))
}

/// Resolve the adb executable. Checks explicit overrides, the Android SDK
/// locations, then falls back to `adb` on PATH.
pub fn adb_path() -> PathBuf {
    for var in ["FRAMESCOPE_ADB", "ADB_PATH"] {
        if let Ok(p) = std::env::var(var) {
            if !p.is_empty() {
                return PathBuf::from(p);
            }
        }
    }

    let mut candidates: Vec<PathBuf> = Vec::new();
    for var in ["ANDROID_HOME", "ANDROID_SDK_ROOT"] {
        if let Ok(sdk) = std::env::var(var) {
            candidates.push(
                PathBuf::from(sdk)
                    .join("platform-tools")
                    .join(adb_bin()),
            );
        }
    }
    if let Some(home) = home_dir() {
        candidates.push(
            home.join("Library/Android/sdk/platform-tools")
                .join(adb_bin()),
        );
        candidates.push(home.join("Android/Sdk/platform-tools").join(adb_bin()));
        candidates.push(
            home.join("AppData/Local/Android/Sdk/platform-tools")
                .join(adb_bin()),
        );
    }
    for c in candidates {
        if c.exists() {
            return c;
        }
    }
    PathBuf::from(adb_bin())
}

fn run_adb(args: &[&str]) -> Result<String, String> {
    let path = adb_path();
    let out = Command::new(&path).args(args).output().map_err(|e| {
        format!(
            "could not launch adb at {}: {e} — install Android platform-tools or set FRAMESCOPE_ADB",
            path.display()
        )
    })?;
    if !out.status.success() {
        return Err(format!(
            "adb {:?} failed: {}",
            args,
            String::from_utf8_lossy(&out.stderr).trim()
        ));
    }
    Ok(String::from_utf8_lossy(&out.stdout).to_string())
}

/// Like `run_adb`, but returns the combined stdout+stderr even when adb exits
/// non-zero (e.g. `adb connect` prints "failed to connect …" and exits 1) so
/// the message can be surfaced to the user.
fn run_adb_output(args: &[&str]) -> Result<String, String> {
    let path = adb_path();
    let out = Command::new(&path).args(args).output().map_err(|e| {
        format!("could not launch adb at {}: {e}", path.display())
    })?;
    let mut s = String::from_utf8_lossy(&out.stdout).trim().to_string();
    let err = String::from_utf8_lossy(&out.stderr);
    let err = err.trim();
    if !err.is_empty() {
        if !s.is_empty() {
            s.push('\n');
        }
        s.push_str(err);
    }
    if s.is_empty() {
        s = if out.status.success() {
            "done".into()
        } else {
            "adb command failed".into()
        };
    }
    Ok(s)
}

/// Run a shell command line on a specific device.
pub fn shell(serial: &str, command: &str) -> Result<String, String> {
    run_adb(&["-s", serial, "shell", command])
}

/// `adb pair <host:port> <code>` — Android 11+ wireless-debug pairing.
pub fn pair(host_port: &str, code: &str) -> Result<String, String> {
    run_adb_output(&["pair", host_port, code])
}

/// `adb connect <host:port>` — attach a wireless device.
pub fn connect(host_port: &str) -> Result<String, String> {
    run_adb_output(&["connect", host_port])
}

/// `adb devices -l`
pub fn list_devices() -> Result<Vec<DeviceInfo>, String> {
    let out = run_adb(&["devices", "-l"])?;
    let mut devices = Vec::new();
    for line in out.lines().skip(1) {
        let line = line.trim();
        if line.is_empty() || line.starts_with('*') {
            continue;
        }
        let mut parts = line.split_whitespace();
        let serial = match parts.next() {
            Some(s) => s.to_string(),
            None => continue,
        };
        let state = parts.next().unwrap_or("unknown").to_string();
        let mut model = None;
        for p in parts {
            if let Some(m) = p.strip_prefix("model:") {
                model = Some(m.replace('_', " "));
            }
        }
        devices.push(DeviceInfo {
            serial,
            state,
            model,
        });
    }
    Ok(devices)
}

/// Extract the package from an Android component token like
/// `com.pkg/com.pkg.MainActivity` (possibly wrapped in `{...}`).
fn parse_component_package(s: &str) -> Option<String> {
    for tok in s.split_whitespace() {
        let tok = tok.trim_matches(|c| c == '{' || c == '}');
        if let Some(idx) = tok.find('/') {
            let pkg = &tok[..idx];
            if pkg.contains('.')
                && pkg
                    .chars()
                    .next()
                    .map_or(false, |c| c.is_ascii_alphabetic())
            {
                return Some(pkg.to_string());
            }
        }
    }
    None
}

/// Best-effort detection of the app currently in the foreground.
pub fn foreground_package(serial: &str) -> Result<Option<String>, String> {
    let probes = [
        "dumpsys activity activities | grep -E 'mResumedActivity|topResumedActivity' | head -1",
        "dumpsys window | grep -E 'mCurrentFocus|mFocusedApp' | head -2",
    ];
    for p in probes {
        if let Ok(out) = shell(serial, p) {
            if let Some(pkg) = parse_component_package(&out) {
                return Ok(Some(pkg));
            }
        }
    }
    Ok(None)
}

/// Third-party packages, with the foreground app flagged and sorted first.
pub fn list_packages(serial: &str) -> Result<Vec<PackageInfo>, String> {
    let out = shell(serial, "pm list packages -3")?;
    let fg = foreground_package(serial).ok().flatten();
    let mut pkgs: Vec<PackageInfo> = out
        .lines()
        .filter_map(|l| l.trim().strip_prefix("package:").map(|p| p.trim().to_string()))
        .filter(|p| !p.is_empty())
        .map(|p| PackageInfo {
            foreground: Some(&p) == fg.as_ref(),
            package: p,
        })
        .collect();
    pkgs.sort_by(|a, b| {
        b.foreground
            .cmp(&a.foreground)
            .then_with(|| a.package.cmp(&b.package))
    });
    if let Some(f) = &fg {
        if !pkgs.iter().any(|p| &p.package == f) {
            pkgs.insert(
                0,
                PackageInfo {
                    package: f.clone(),
                    foreground: true,
                },
            );
        }
    }
    Ok(pkgs)
}

/// Resolve a package to its (first) running pid via `pidof`.
pub fn pid_of(serial: &str, package: &str) -> Option<u32> {
    let out = shell(serial, &format!("pidof {package}")).ok()?;
    out.split_whitespace().next()?.parse().ok()
}
