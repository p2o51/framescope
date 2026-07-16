pub mod adb;
mod commands;
pub mod metrics;
pub mod model;
mod qr;
mod sampler;
mod session;
pub mod timestats;

use commands::AppState;
use std::sync::Mutex;
use tauri::Manager;

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_dialog::init())
        .setup(|app| {
            let dir = app
                .path()
                .app_data_dir()
                .map_err(|e| format!("no app data dir: {e}"))?;
            std::fs::create_dir_all(&dir)?;
            let db_path = dir.join("framescope.db");
            session::init_db(&db_path)?;
            app.manage(AppState {
                db_path,
                sampler: Mutex::new(None),
            });
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            commands::list_devices,
            commands::list_packages,
            commands::foreground_package,
            commands::adb_pair,
            commands::adb_connect,
            commands::qr_pair_info,
            commands::qr_pair_poll,
            commands::start_capture,
            commands::stop_capture,
            commands::list_sessions,
            commands::session_samples,
            commands::export_session_csv,
            commands::delete_session,
            commands::write_text_file,
        ])
        .run(tauri::generate_context!())
        .expect("error while running FrameScope");
}
