#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod capture;
mod clipboard;
mod pin;

use tauri::{Manager, WindowEvent};

fn main() {
    tauri::Builder::default()
        .manage(clipboard::SystemClipboard::default())
        .manage(pin::Pins::default())
        .on_window_event(|window, event| {
            if matches!(event, WindowEvent::Destroyed) {
                window.state::<pin::Pins>().forget(window.label());
            }
        })
        .invoke_handler(tauri::generate_handler![
            clipboard::copy_text,
            clipboard::read_text,
            clipboard::read_image,
            clipboard::copy_png,
            capture::list_monitors,
            capture::capture_screen,
            pin::pin_png,
            pin::pin_image
        ])
        .run(tauri::generate_context!())
        .expect("failed to run DevKit");
}
