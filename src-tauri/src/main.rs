#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod capture;
mod clipboard;
mod expansion;
mod history;
mod mouse;
mod pin;
mod snippets;

use std::sync::Mutex;
use tauri::menu::{Menu, MenuItem};
use tauri::tray::TrayIconBuilder;
use tauri::{AppHandle, Manager, WebviewWindowBuilder, WindowEvent};

const LOGIN_ARG: &str = "--autostart";

fn login_launch(args: impl IntoIterator<Item = impl AsRef<std::ffi::OsStr>>) -> bool {
    args.into_iter()
        .skip(1)
        .any(|arg| arg.as_ref() == LOGIN_ARG)
}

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
    let mut context = tauri::generate_context!();
    let background = login_launch(std::env::args_os());
    if background {
        // Keep the config for show_main_window. Creating even a hidden webview can
        // take focus and load every tool before the user needs the toolbox.
        if let Some(main) = context
            .config_mut()
            .app
            .windows
            .iter_mut()
            .find(|w| w.label == "main")
        {
            main.create = false;
        }
    }
    let startup = tauri_plugin_autostart::Builder::new()
        .app_name(&context.config().identifier)
        .arg(LOGIN_ARG)
        .build();
    let builder = tauri::Builder::default();
    #[cfg(target_os = "macos")]
    let builder = builder.activate_ignoring_other_apps(!background);
    builder
        .plugin(tauri_plugin_single_instance::init(|app, args, _| {
            if !login_launch(args) {
                activate_main(app);
            }
        }))
        .plugin(startup)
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
            #[cfg(target_os = "macos")]
            mouse::setup(app.handle());
            #[cfg(target_os = "macos")]
            history::setup(app.handle());
            Ok(())
        })
        .on_window_event(|window, event| match event {
            WindowEvent::CloseRequested { api, .. } if window.label() == "main" => {
                api.prevent_close();
                if let Err(err) = window.hide() {
                    eprintln!("无法隐藏 DevKit 主窗口：{err}");
                }
            }
            #[cfg(target_os = "macos")]
            WindowEvent::CloseRequested { api, .. } if window.label() == "clipboard" => {
                api.prevent_close();
                let _ = history::dismiss(window.app_handle());
            }
            WindowEvent::Destroyed => window.state::<pin::Pins>().forget(window.label()),
            _ => {}
        })
        .invoke_handler(tauri::generate_handler![
            clipboard::copy_text,
            clipboard::read_text,
            clipboard::read_image,
            clipboard::copy_png,
            history::clipboard_history,
            capture::list_monitors,
            capture::capture_screen,
            pin::pin_png,
            snippets::list_snippets,
            snippets::save_snippet,
            snippets::delete_snippet,
            snippets::render_snippet,
            expansion::expansion_status,
            expansion::set_expansion_enabled,
            mouse::mouse_export,
            mouse::mouse_load,
            mouse::mouse_save,
            mouse::mouse_status,
            mouse::mouse_pick_app,
            mouse::mouse_app_icons,
            pin::pin_image
        ])
        .build(context)
        .expect("failed to build DevKit")
        .run(|_app, _event| {
            #[cfg(target_os = "macos")]
            match _event {
                tauri::RunEvent::Reopen { .. } => activate_main(_app),
                tauri::RunEvent::Exit => {
                    history::shutdown();
                    mouse::shutdown();
                    expansion::shutdown(_app);
                }
                _ => {}
            }
        });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_login_launch_skips_the_toolbox() {
        assert!(login_launch(["DevKit Preview", LOGIN_ARG]));
        assert!(login_launch(["DevKit", "-psn_123", LOGIN_ARG]));
        assert!(!login_launch(["DevKit"]));
        assert!(!login_launch([LOGIN_ARG]));
        assert!(!login_launch(["DevKit", "--autostart=false"]));
    }
}
