//! Tauri command handlers exposed to the frontend via `invoke`.

use crate::model::{DeviceInfo, PackageInfo, Sample, SessionMeta, StartConfig};
use crate::sampler::SamplerControl;
use crate::{adb, sampler, session};
use std::path::PathBuf;
use std::sync::Mutex;
use tauri::{AppHandle, State};

/// Shared application state managed by Tauri.
pub struct AppState {
    pub db_path: PathBuf,
    pub sampler: Mutex<Option<SamplerControl>>,
}

#[tauri::command]
pub fn list_devices() -> Result<Vec<DeviceInfo>, String> {
    adb::list_devices()
}

#[tauri::command]
pub fn list_packages(serial: String) -> Result<Vec<PackageInfo>, String> {
    adb::list_packages(&serial)
}

#[tauri::command]
pub fn foreground_package(serial: String) -> Result<Option<String>, String> {
    adb::foreground_package(&serial)
}

#[tauri::command]
pub fn adb_pair(hostport: String, code: String) -> Result<String, String> {
    adb::pair(hostport.trim(), code.trim())
}

#[tauri::command]
pub fn adb_connect(hostport: String) -> Result<String, String> {
    adb::connect(hostport.trim())
}

#[tauri::command]
pub fn qr_pair_info() -> Result<crate::model::QrPairInfo, String> {
    crate::qr::generate()
}

#[tauri::command]
pub fn qr_pair_poll(service: String, password: String) -> crate::model::QrPairStatus {
    adb::qr_pair_poll(&service, &password)
}

#[tauri::command]
pub fn start_capture(
    app: AppHandle,
    state: State<AppState>,
    config: StartConfig,
) -> Result<i64, String> {
    if config.serial.is_empty() {
        return Err("no device selected".into());
    }
    if config.package.is_empty() && config.layer_mode != "global" {
        return Err("no target package selected".into());
    }

    let mut guard = state.sampler.lock().map_err(|_| "state poisoned")?;
    if guard.is_some() {
        return Err("a capture is already running".into());
    }

    // Verify the device is reachable before committing a session row.
    let devices = adb::list_devices()?;
    if !devices.iter().any(|d| d.serial == config.serial) {
        return Err(format!("device {} is not connected", config.serial));
    }

    let conn = session::open(&state.db_path)?;
    let name = format!("{} · {}", config.package, config.layer_mode);
    let session_id = session::create_session(&conn, &config, &name)?;
    drop(conn);

    let control = sampler::spawn(app, state.db_path.clone(), config, session_id);
    *guard = Some(control);
    Ok(session_id)
}

#[tauri::command]
pub fn stop_capture(state: State<AppState>) -> Result<(), String> {
    let mut guard = state.sampler.lock().map_err(|_| "state poisoned")?;
    if let Some(mut control) = guard.take() {
        control.stop();
    }
    Ok(())
}

#[tauri::command]
pub fn list_sessions(state: State<AppState>) -> Result<Vec<SessionMeta>, String> {
    let conn = session::open(&state.db_path)?;
    session::list_sessions(&conn)
}

#[tauri::command]
pub fn session_samples(state: State<AppState>, id: i64) -> Result<Vec<Sample>, String> {
    let conn = session::open(&state.db_path)?;
    session::session_samples(&conn, id)
}

#[tauri::command]
pub fn export_session_csv(state: State<AppState>, id: i64, path: String) -> Result<(), String> {
    let conn = session::open(&state.db_path)?;
    session::export_csv(&conn, id, &path)
}

#[tauri::command]
pub fn delete_session(state: State<AppState>, id: i64) -> Result<(), String> {
    let conn = session::open(&state.db_path)?;
    session::delete_session(&conn, id)
}

/// Write a frontend-generated document (e.g. the HTML session report) to a
/// path the user picked in the save dialog.
#[tauri::command]
pub fn write_text_file(path: String, content: String) -> Result<(), String> {
    std::fs::write(&path, content).map_err(|e| e.to_string())
}
