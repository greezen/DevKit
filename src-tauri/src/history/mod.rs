use serde_json::Value;

#[cfg(target_os = "macos")]
mod platform {
    use super::*;
    use std::{
        ffi::{c_char, c_void, CStr, CString},
        sync::{Mutex, OnceLock},
    };
    use tauri::{AppHandle, Emitter, Manager, WebviewUrl, WebviewWindowBuilder};

    const PANEL: &str = "clipboard";
    static OPEN: Mutex<()> = Mutex::new(());

    static APP: OnceLock<AppHandle> = OnceLock::new();

    unsafe extern "C" {
        fn dk_history_init(path: *const c_char, callback: extern "C" fn(i32, *const c_char));
        fn dk_history_request(bytes: *const u8, length: usize) -> *mut c_char;
        fn dk_history_stop();
        fn dk_history_present(window: *mut c_void, view: *mut c_void, toggle: bool) -> bool;
        fn DKClipDismissPanel(restore: bool);
    }

    // Both callers run on blocking workers. Never wait for window creation on the UI thread.
    fn present(app: &AppHandle, toggle: bool) -> tauri::Result<()> {
        let _guard = OPEN.lock().unwrap_or_else(|err| err.into_inner());
        let window = match app.get_webview_window(PANEL) {
            Some(window) => window,
            None => WebviewWindowBuilder::new(
                app,
                PANEL,
                WebviewUrl::App("src/tools/clipboard/panel.html".into()),
            )
            .title("剪贴板历史 · DevKit")
            .inner_size(820., 520.)
            .min_inner_size(650., 400.)
            .decorations(false)
            .visible(false)
            .focused(false)
            .accept_first_mouse(true)
            .disable_drag_drop_handler()
            .build()?,
        };
        let app = app.clone();
        window.with_webview(move |view| {
            // The first page load also initializes the list if IPC is not listening yet.
            if unsafe { dk_history_present(view.ns_window(), view.inner(), toggle) } {
                let _ = app.emit_to(PANEL, "devkit://clipboard-open", ());
            }
        })
    }

    pub fn dismiss(app: &AppHandle) -> tauri::Result<()> {
        app.run_on_main_thread(|| unsafe { DKClipDismissPanel(true) })
    }

    extern "C" fn signal(event: i32, message: *const c_char) {
        let Some(app) = APP.get() else { return };
        match event {
            0 => {
                let _ = app.emit_to(PANEL, "devkit://clipboard-changed", ());
            }
            1 => {
                let app = app.clone();
                tauri::async_runtime::spawn_blocking(move || {
                    if let Err(err) = present(&app, true) {
                        eprintln!("无法打开剪贴板窗口：{err}");
                    }
                });
            }
            2 if !message.is_null() => {
                // Only fixed status strings cross the event channel, never clipboard data.
                let text = unsafe { CStr::from_ptr(message) }.to_string_lossy();
                let _ = app.emit_to(PANEL, "devkit://clipboard-notice", &text);
                let _ = app.emit_to("main", "devkit://clipboard-notice", text);
            }
            3 => {
                let _ = app.emit_to(PANEL, "devkit://clipboard-closed", ());
            }
            _ => {}
        }
    }

    pub fn setup(app: &AppHandle) {
        let Ok(dir) = app.path().app_config_dir() else {
            return;
        };
        let Ok(path) = CString::new(dir.as_os_str().as_encoded_bytes()) else {
            return;
        };
        if APP.set(app.clone()).is_ok() {
            unsafe { dk_history_init(path.as_ptr(), signal) };
        }
    }

    pub fn shutdown() {
        if APP.get().is_some() {
            unsafe { dk_history_stop() };
        }
    }

    pub fn request(window: tauri::WebviewWindow, payload: Value) -> Result<Value, String> {
        match (window.label(), payload["op"].as_str()) {
            ("main", Some("openPanel")) => {
                return present(window.app_handle(), false)
                    .map(|_| Value::Null)
                    .map_err(|err| err.to_string())
            }
            (PANEL, Some("dismissPanel")) => {
                return dismiss(window.app_handle())
                    .map(|_| Value::Null)
                    .map_err(|err| err.to_string())
            }
            ("main", Some("deactivate")) | (PANEL, _) => {}
            _ => return Err("此窗口不能执行该剪贴板操作".into()),
        }
        let bytes = serde_json::to_vec(&payload).map_err(|_| "无效的剪贴板请求")?;
        if bytes.len() > 8 * 1024 * 1024 {
            return Err("剪贴板请求过大".into());
        }
        let ptr = unsafe { dk_history_request(bytes.as_ptr(), bytes.len()) };
        if ptr.is_null() {
            return Err("剪贴板历史未启动".into());
        }
        let response = serde_json::from_slice::<Value>(unsafe { CStr::from_ptr(ptr) }.to_bytes());
        unsafe { libc::free(ptr.cast()) };
        let mut response = response.map_err(|_| "剪贴板服务响应无效")?;
        if let Some(error) = response["error"].as_str() {
            return Err(error.to_owned());
        }
        Ok(response["data"].take())
    }
}

#[cfg(target_os = "macos")]
pub use platform::{dismiss, setup, shutdown};

#[tauri::command]
pub async fn clipboard_history(
    window: tauri::WebviewWindow,
    request: Value,
) -> Result<Value, String> {
    #[cfg(target_os = "macos")]
    {
        tauri::async_runtime::spawn_blocking(move || platform::request(window, request))
            .await
            .map_err(|_| "剪贴板历史服务异常".to_string())?
    }
    #[cfg(not(target_os = "macos"))]
    let _ = window;
    #[cfg(not(target_os = "macos"))]
    match request["op"].as_str() {
        Some("list" | "deactivate") => Ok(serde_json::json!({"supported":false})),
        _ => Err("剪贴板历史仅支持 macOS 桌面版".into()),
    }
}
