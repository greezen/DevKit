mod config;

use serde_json::{json, Value};
use std::path::PathBuf;
use tauri::{AppHandle, Manager};

fn path(app: &AppHandle) -> Result<PathBuf, String> {
    app.path()
        .app_config_dir()
        .map(|dir| dir.join("mouse.json"))
        .map_err(|e| e.to_string())
}

#[cfg(target_os = "macos")]
fn native(request: Value) -> Result<Value, String> {
    use std::ffi::{c_char, CStr};
    unsafe extern "C" {
        fn dk_mouse_request(bytes: *const u8, size: usize) -> *mut c_char;
    }
    let bytes = serde_json::to_vec(&request).map_err(|e| e.to_string())?;
    // The synchronous call borrows bytes and returns a strndup-owned JSON string.
    let response = unsafe { dk_mouse_request(bytes.as_ptr(), bytes.len()) };
    if response.is_null() {
        return Err("鼠标手势服务没有响应".into());
    }
    let result = serde_json::from_slice(unsafe { CStr::from_ptr(response) }.to_bytes());
    unsafe { libc::free(response.cast()) };
    result.map_err(|e| format!("无法读取鼠标状态：{e}"))
}

#[cfg(not(target_os = "macos"))]
fn native(_: Value) -> Result<Value, String> {
    Ok(json!({"supported": false, "running": false, "devices": []}))
}

#[cfg(target_os = "macos")]
pub fn setup(app: &AppHandle) {
    let result = path(app)
        .and_then(|file| config::load(&file))
        .and_then(|value| {
            if let Some(config) = value.filter(|c| c["enabled"] == true) {
                native(json!({"config":config}))?;
            }
            Ok(())
        });
    if let Err(err) = result {
        eprintln!("未启动鼠标手势：{err}");
    }
}

#[cfg(target_os = "macos")]
pub fn shutdown() {
    let _ = native(json!({"config":{"enabled":false}}));
}

#[tauri::command]
pub fn mouse_load(app: AppHandle) -> Result<Value, String> {
    config::load(&path(&app)?).map(|c| c.unwrap_or(Value::Null))
}

#[tauri::command]
pub fn mouse_status(diagnose: bool) -> Result<Value, String> {
    native(json!({"diagnose":diagnose}))
}

#[tauri::command]
pub fn mouse_save(app: AppHandle, config: Value, prompt: bool) -> Result<Value, String> {
    if !cfg!(target_os = "macos") && config["enabled"] == true {
        return Err("鼠标手势仅支持 macOS 桌面版".into());
    }
    if config["enabled"] == false {
        // Stopping input interception must work even if persistence fails.
        let stopped = native(json!({"config":{"enabled":false}}))?;
        config::save(&path(&app)?, &config)
            .map_err(|e| format!("已停止，本次设置未保存，重新启动可能恢复旧设置。{e}"))?;
        return Ok(stopped);
    }
    config::save(&path(&app)?, &config)?;
    native(json!({"config":config,"prompt":prompt}))
}

#[tauri::command]
pub fn mouse_pick_app() -> Result<Value, String> {
    native(json!({"pick":true}))
}

#[tauri::command]
pub fn mouse_app_icons(ids: Vec<String>) -> Result<Value, String> {
    if ids.len() > 64 || ids.iter().any(|s| s.len() > 512 || s.contains('\0')) {
        return Err("应用列表过长或无效".into());
    }
    native(json!({"icons":ids}))
}

#[tauri::command]
pub fn mouse_export(app: AppHandle, ids: Vec<String>, drag: bool) -> Result<Value, String> {
    use std::collections::HashSet;
    let stored = config::load(&path(&app)?)?.ok_or("请先保存规则")?;
    let all = stored["rules"].as_array().ok_or("缺少手势规则")?;
    let selected: HashSet<_> = ids.into_iter().collect();
    let rules: Vec<_> = all
        .iter()
        .filter(|rule| rule["id"].as_str().is_some_and(|id| selected.contains(id)))
        .collect();
    if rules.is_empty() || rules.len() != selected.len() {
        return Err("未选中规则或规则已变化，请重新选择".into());
    }
    native(json!({"export":rules, "drag":drag}))
}
