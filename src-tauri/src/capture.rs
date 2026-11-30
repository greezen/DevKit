use std::{thread, time::Duration};

use serde::Serialize;
use tauri::{ipc::Response, WebviewWindow};

#[derive(Serialize)]
pub struct MonitorInfo {
    id: u32,
    name: String,
    primary: bool,
}

#[tauri::command]
pub async fn list_monitors() -> Result<Vec<MonitorInfo>, String> {
    #[cfg(target_os = "windows")]
    {
        xcap::Monitor::all()
            .map_err(|err| err.to_string())?
            .into_iter()
            .enumerate()
            .map(|(i, monitor)| {
                Ok(MonitorInfo {
                    id: monitor.id().map_err(|err| err.to_string())?,
                    name: monitor
                        .friendly_name()
                        .unwrap_or_else(|_| format!("显示器 {}", i + 1)),
                    primary: monitor.is_primary().unwrap_or(false),
                })
            })
            .collect()
    }
    #[cfg(not(target_os = "windows"))]
    Ok(Vec::new())
}

#[cfg(target_os = "macos")]
async fn capture(_: Option<u32>) -> Result<Vec<u8>, String> {
    let folder = tempfile::tempdir().map_err(|err| err.to_string())?;
    let file = folder.path().join("capture.png");
    let status = std::process::Command::new("/usr/sbin/screencapture")
        .args(["-i", "-s", "-x", "-t", "png"])
        .arg(&file)
        .status()
        .map_err(|err| err.to_string())?;
    if !status.success() || !file.exists() {
        return Err("已取消截图，或系统未授权。可在系统设置的「隐私与安全性 → 屏幕录制」中授权后重开 DevKit。".into());
    }
    std::fs::read(file).map_err(|err| err.to_string())
}

#[cfg(target_os = "windows")]
async fn capture(id: Option<u32>) -> Result<Vec<u8>, String> {
    let monitor = xcap::Monitor::all()
        .map_err(|err| err.to_string())?
        .into_iter()
        .find(|monitor| monitor.id().ok() == id)
        .ok_or("显示器已断开，请重新打开截图工具。")?;
    let image = monitor
        .capture_image()
        .map_err(|err| format!("无法截取显示器：{err}"))?;
    crate::clipboard::encode_png(&image)
}

#[cfg(target_os = "linux")]
async fn capture(_: Option<u32>) -> Result<Vec<u8>, String> {
    use ashpd::desktop::screenshot::Screenshot;
    let request = Screenshot::request()
        .interactive(true)
        .send()
        .await
        .map_err(|err| format!("请确认桌面已启用 Screenshot portal：{err}"))?;
    let screenshot = request
        .response()
        .map_err(|err| format!("截图已取消或无法读取：{err}"))?;
    let path = tauri::Url::parse(screenshot.uri().as_str())
        .map_err(|err| err.to_string())?
        .to_file_path()
        .map_err(|_| "系统未返回本地截图文件。")?;
    std::fs::read(path).map_err(|err| err.to_string())
}

#[tauri::command]
pub async fn capture_screen(window: WebviewWindow, id: Option<u32>) -> Result<Response, String> {
    window.hide().map_err(|err| err.to_string())?;
    // Give the compositor one transition before it captures the desktop.
    thread::sleep(Duration::from_millis(250));
    let result = capture(id).await;
    window.show().map_err(|err| err.to_string())?;
    let _ = window.set_focus();
    result.map(Response::new)
}
