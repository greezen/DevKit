#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod capture;
mod clipboard;
mod expansion;
mod pin;
mod snippets;

use std::sync::Mutex;
use tauri::menu::{Menu, MenuItem};
use tauri::tray::TrayIconBuilder;
use tauri::{AppHandle, Manager, WebviewWindowBuilder, WindowEvent};

struct MainWindowActivation(Mutex<()>);

fn show_main_window(app: &AppHandle) -> tauri::Result<()> {
    // Tauri creates the initial window before our setup callback registers this state.
    let Some(activation) = app.try_state::<MainWindowActivation>() else {
        return Ok(());
    };
    let _guard = activation.0.lock().unwrap_or_else(|err| err.into_inner());
    let main = match app.get_webview_window("main") {
        Some(window) => window,
        None => {
            let config = app
                .config()
                .app
                .windows
                .iter()
                .find(|w| w.label == "main")
                .ok_or(tauri::Error::WindowNotFound)?;
            WebviewWindowBuilder::from_config(app, config)?.build()?
        }
    };
    if main.is_minimized()? {
        main.unminimize()?;
    }
    main.show()?;
    main.set_focus()
}

fn activate_main(app: &AppHandle) {
    let app = app.clone();
    // Creating a WebView2 window inside a Windows event callback can deadlock.
    tauri::async_runtime::spawn_blocking(move || {
        if let Err(err) = show_main_window(&app) {
            eprintln!("无法打开 DevKit 主窗口：{err}");
        }
    });
}

fn setup_tray(app: &AppHandle) -> tauri::Result<()> {
    let show = MenuItem::with_id(app, "show-main", "显示主窗口", true, None::<&str>)?;
    let quit = MenuItem::with_id(app, "quit-devkit", "退出 DevKit", true, None::<&str>)?;
    let menu = Menu::with_items(app, &[&show, &quit])?;
    let mut tray = TrayIconBuilder::new().tooltip("DevKit").menu(&menu);
    if let Some(icon) = app.default_window_icon() {
        tray = tray.icon(icon.clone());
    }
    tray.on_menu_event(|app, event| match event.id().as_ref() {
        "show-main" => activate_main(app),
        "quit-devkit" => app.exit(0),
        _ => {}
    })
    .build(app)?;
    Ok(())
}

fn main() {
    tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, _, _| {
            activate_main(app)
        }))
        .manage(clipboard::SystemClipboard::default())
        .manage(pin::Pins::default())
        .manage(expansion::Expansion::default())
        .setup(|app| {
            app.manage(MainWindowActivation(Mutex::new(())));
            if let Err(err) = setup_tray(app.handle()) {
                // Launching DevKit again still restores the main window on desktops without a tray.
                eprintln!("无法创建 DevKit 托盘图标：{err}");
            }
            expansion::setup(app.handle());
            Ok(())
        })
        .on_window_event(|window, event| match event {
            WindowEvent::CloseRequested { api, .. } if window.label() == "main" => {
                api.prevent_close();
                if let Err(err) = window.hide() {
                    eprintln!("无法隐藏 DevKit 主窗口：{err}");
                }
            }
            WindowEvent::Destroyed => window.state::<pin::Pins>().forget(window.label()),
            _ => {}
        })
        .invoke_handler(tauri::generate_handler![
            clipboard::copy_text,
            clipboard::read_text,
            clipboard::read_image,
            clipboard::copy_png,
            capture::list_monitors,
            capture::capture_screen,
            pin::pin_png,
            snippets::list_snippets,
            snippets::save_snippet,
            snippets::delete_snippet,
            snippets::render_snippet,
            expansion::expansion_status,
            expansion::set_expansion_enabled,
            pin::pin_image
        ])
        .build(tauri::generate_context!())
        .expect("failed to build DevKit")
        .run(|_app, _event| {
            #[cfg(target_os = "macos")]
            match _event {
                tauri::RunEvent::Reopen { .. } => activate_main(_app),
                tauri::RunEvent::Exit => expansion::shutdown(_app),
                _ => {}
            }
        });
}
