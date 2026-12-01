fn main() {
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("macos") {
        let source = "src/expansion/macos.m";
        cc::Build::new()
            .file(source)
            .flag("-fobjc-arc")
            .compile("devkit_expansion_mac");
        println!("cargo:rerun-if-changed={source}");
        for framework in ["ApplicationServices", "AppKit", "Carbon"] {
            println!("cargo:rustc-link-lib=framework={framework}");
        }
    }

    let manifest = tauri_build::AppManifest::new().commands(&[
        "copy_text",
        "read_text",
        "read_image",
        "copy_png",
        "list_monitors",
        "capture_screen",
        "pin_png",
        "pin_image",
        "list_snippets",
        "save_snippet",
        "delete_snippet",
        "render_snippet",
        "expansion_status",
        "set_expansion_enabled",
    ]);
    tauri_build::try_build(tauri_build::Attributes::new().app_manifest(manifest))
        .expect("failed to configure DevKit");
}
