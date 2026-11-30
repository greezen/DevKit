use std::{borrow::Cow, io::Cursor, sync::Mutex};

use arboard::{Clipboard, ImageData};
use image::{ImageFormat, RgbaImage};
use tauri::{
    ipc::{InvokeBody, Request, Response},
    State,
};

// X11 clipboard ownership must survive individual commands.
#[derive(Default)]
pub struct SystemClipboard(Mutex<Option<Clipboard>>);

impl SystemClipboard {
    fn access<T>(
        &self,
        action: impl FnOnce(&mut Clipboard) -> Result<T, arboard::Error>,
    ) -> Result<T, String> {
        let mut slot = self.0.lock().map_err(|_| "剪贴板状态异常")?;
        if slot.is_none() {
            *slot = Some(Clipboard::new().map_err(|err| err.to_string())?);
        }
        action(slot.as_mut().expect("clipboard initialized")).map_err(|err| err.to_string())
    }
}

pub fn encode_png(image: &RgbaImage) -> Result<Vec<u8>, String> {
    let mut buffer = Cursor::new(Vec::new());
    image
        .write_to(&mut buffer, ImageFormat::Png)
        .map_err(|err| err.to_string())?;
    Ok(buffer.into_inner())
}

pub fn png_body<'a>(request: &'a Request<'_>) -> Result<&'a [u8], String> {
    match request.body() {
        InvokeBody::Raw(data) if data.starts_with(b"\x89PNG\r\n\x1a\n") => Ok(data),
        _ => Err("图片数据无效，请重新选择。".into()),
    }
}

#[tauri::command]
pub fn copy_text(state: State<'_, SystemClipboard>, text: String) -> Result<(), String> {
    state.access(|clipboard| clipboard.set_text(text))
}

#[tauri::command]
pub fn read_text(state: State<'_, SystemClipboard>) -> Result<String, String> {
    state.access(Clipboard::get_text)
}

#[tauri::command]
pub async fn read_image(state: State<'_, SystemClipboard>) -> Result<Response, String> {
    let data = state.access(Clipboard::get_image)?;
    let width = u32::try_from(data.width).map_err(|_| "图片过宽")?;
    let height = u32::try_from(data.height).map_err(|_| "图片过高")?;
    let image = RgbaImage::from_raw(width, height, data.bytes.into_owned())
        .ok_or("无法读取剪贴板图片。")?;
    Ok(Response::new(encode_png(&image)?))
}

#[tauri::command]
pub async fn copy_png(
    state: State<'_, SystemClipboard>,
    request: Request<'_>,
) -> Result<(), String> {
    let image = image::load_from_memory_with_format(png_body(&request)?, ImageFormat::Png)
        .map_err(|err| err.to_string())?
        .into_rgba8();
    state.access(|clipboard| {
        clipboard.set_image(ImageData {
            width: image.width() as usize,
            height: image.height() as usize,
            bytes: Cow::Owned(image.into_raw()),
        })
    })
}
