use std::{
    collections::HashMap,
    io::Cursor,
    sync::{
        atomic::{AtomicU64, Ordering},
        Mutex,
    },
};

use image::{ImageFormat, ImageReader};
use tauri::{
    ipc::{Request, Response},
    State, WebviewUrl, WebviewWindow, WebviewWindowBuilder,
};

#[derive(Default)]
pub struct Pins {
    next: AtomicU64,
    images: Mutex<HashMap<String, Vec<u8>>>,
}

impl Pins {
    pub fn forget(&self, label: &str) {
        if let Ok(mut images) = self.images.lock() {
            images.remove(label);
        }
    }
}

#[tauri::command]
pub async fn pin_png(
    window: WebviewWindow,
    state: State<'_, Pins>,
    request: Request<'_>,
) -> Result<(), String> {
    let bytes = crate::clipboard::png_body(&request)?;
    let (width, height) = ImageReader::with_format(Cursor::new(bytes), ImageFormat::Png)
        .into_dimensions()
        .map_err(|err| err.to_string())?;

    let monitor = window.current_monitor().map_err(|err| err.to_string())?;
    let density = window.scale_factor().map_err(|err| err.to_string())?;
    let (available_width, available_height) = monitor
        .map(|display| {
            let area = display.work_area().size;
            (
                f64::from(area.width) / density,
                f64::from(area.height) / density,
            )
        })
        .unwrap_or((1280., 800.));
    let w = f64::from(width) / density;
    let h = f64::from(height) / density;
    let factor = (available_width * 0.8 / w)
        .min(available_height * 0.8 / h)
        .min(1.0);
    let id = state.next.fetch_add(1, Ordering::Relaxed) + 1;
    let label = format!("pin-{id}");

    state
        .images
        .lock()
        .map_err(|_| "贴图状态异常")?
        .insert(label.clone(), bytes.to_vec());
    let result = WebviewWindowBuilder::new(
        &window,
        &label,
        WebviewUrl::App("src/tools/snip/pin.html".into()),
    )
    .title(format!("贴图 {id} · DevKit"))
    .inner_size((w * factor).max(96.), (h * factor).max(64.))
    .always_on_top(true)
    .center()
    .build();
    if let Err(err) = result {
        state.forget(&label);
        return Err(err.to_string());
    }
    Ok(())
}

#[tauri::command]
pub fn pin_image(window: WebviewWindow, state: State<'_, Pins>) -> Result<Response, String> {
    let images = state.images.lock().map_err(|_| "贴图状态异常")?;
    let png = images.get(window.label()).ok_or("贴图已关闭。")?;
    Ok(Response::new(png.clone()))
}
