fn main() {
    let manifest = tauri_build::AppManifest::new().commands(&[
        "copy_text",
        "read_text",
        "read_image",
        "copy_png",
        "list_monitors",
        "capture_screen",
        "pin_png",
        "pin_image",
    ]);
    tauri_build::try_build(tauri_build::Attributes::new().app_manifest(manifest))
        .expect("failed to configure DevKit");
}
