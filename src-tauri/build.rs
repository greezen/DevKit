fn main() {
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("macos") {
        let source = "src/expansion/macos.m";
        cc::Build::new()
            .file(source)
            .flag("-fobjc-arc")
            .compile("devkit_expansion_mac");
        println!("cargo:rerun-if-changed={source}");
        let mut mouse = cc::Build::new();
        for name in [
            "macos", "gestures", "drawing", "overlay", "actions", "devices", "wheel", "transfer",
        ] {
            mouse.file(format!("src/mouse/{name}.m"));
        }
        mouse.flag("-fobjc-arc").compile("devkit_mouse_mac");
        println!("cargo:rerun-if-changed=src/mouse");
        let mut history = cc::Build::new();
        for name in [
            "engine",
            "pasteboard",
            "store",
            "shortcut",
            "panel",
            "share",
            "vision",
            "service",
        ] {
            history.file(format!("src/history/{name}.m"));
        }
        history.flag("-fobjc-arc").compile("devkit_history_mac");
        println!("cargo:rerun-if-changed=src/history");
        for framework in [
            "ApplicationServices",
            "AppKit",
            "QuartzCore",
            "Carbon",
            "IOKit",
            "UniformTypeIdentifiers",
            "ImageIO",
            "CoreGraphics",
            "Vision",
            "Security",
        ] {
            println!("cargo:rustc-link-lib=framework={framework}");
        }
    }

    let manifest = tauri_build::AppManifest::new().commands(&[
        "clipboard_history",
        "mouse_export",
        "mouse_load",
        "mouse_save",
        "mouse_status",
        "mouse_pick_app",
        "mouse_app_icons",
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
