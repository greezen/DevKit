use super::{Engine, Key};
use std::{
    ffi::c_void,
    sync::{Arc, OnceLock},
};

// FocusMode::RequireSuffix in macos.m. Other modes are passed back to their native owner unchanged.
const REQUIRE_SUFFIX: u8 = 0;

unsafe extern "C" {
    fn dk_mac_watch_start(
        ctx: *mut c_void,
        prompt: bool,
        tracking: extern "C" fn(*mut c_void) -> bool,
        key: extern "C" fn(*mut c_void, i32, i32, usize, u8),
        release: extern "C" fn(*mut c_void),
        error: *mut i32,
    ) -> *mut c_void;
    fn dk_mac_watch_stop(handle: *mut c_void);
    fn dk_mac_current(
        pid: i32,
        focus: usize,
        prefix: *const u8,
        size: usize,
        caret: *mut i64,
        focus_mode: u8,
        text_verified: *mut bool,
        ctx: *mut c_void,
        valid: extern "C" fn(*mut c_void) -> bool,
    ) -> bool;
    fn dk_ax_retain(focus: usize);
    fn dk_ax_release(focus: usize);
    fn dk_ax_equal(a: usize, b: usize) -> bool;
    fn dk_mac_replace(
        pid: i32,
        focus: usize,
        original_caret: i64,
        prefix: *const u8,
        prefix_size: usize,
        bytes: *const u8,
        size: usize,
        ctx: *mut c_void,
        valid: extern "C" fn(*mut c_void) -> bool,
        focus_mode: u8,
    ) -> i32;
}

struct Focus(usize);
impl Drop for Focus {
    fn drop(&mut self) {
        unsafe { dk_ax_release(self.0) };
    }
}

#[derive(Clone)]
pub(super) struct Target {
    pid: i32,
    focus: Arc<Focus>,
    verified: Arc<OnceLock<VerifiedCaret>>,
    focus_mode: u8,
}

#[derive(Clone, Copy, PartialEq)]
struct VerifiedCaret {
    position: i64,
    text_verified: bool,
}
impl PartialEq for Target {
    fn eq(&self, other: &Self) -> bool {
        self.pid == other.pid && unsafe { dk_ax_equal(self.focus.0, other.focus.0) }
    }
}
impl Eq for Target {}

// The Objective-C observer owns the Box while its callbacks can run.
extern "C" fn release(ctx: *mut c_void) {
    drop(unsafe { Box::from_raw(ctx.cast::<Arc<Engine>>()) });
}

extern "C" fn tracking(ctx: *mut c_void) -> bool {
    unsafe { &*ctx.cast::<Arc<Engine>>() }.tracking()
}

extern "C" fn key(ctx: *mut c_void, event: i32, pid: i32, focus: usize, focus_mode: u8) {
    let engine = unsafe { &*ctx.cast::<Arc<Engine>>() };
    if focus == 0 {
        engine.interrupt();
        return;
    }
    let key = match event {
        -2 => Key::Backspace,
        0..=127 => Key::Ascii(event as u8),
        _ => {
            engine.interrupt();
            return;
        }
    };
    unsafe { dk_ax_retain(focus) };
    engine.key(
        Target {
            pid,
            focus: Arc::new(Focus(focus)),
            verified: Arc::default(),
            focus_mode,
        },
        key,
    );
}

pub(super) struct Watch(usize);

impl Drop for Watch {
    fn drop(&mut self) {
        unsafe { dk_mac_watch_stop(self.0 as *mut c_void) };
    }
}

pub(super) fn supported() -> Result<(), String> {
    Ok(())
}

pub(super) fn start(engine: Arc<Engine>, prompt: bool) -> Result<Watch, String> {
    let context = Box::into_raw(Box::new(engine)).cast();
    let mut error = 0;
    let handle = unsafe { dk_mac_watch_start(context, prompt, tracking, key, release, &mut error) };
    if handle.is_null() {
        Err(error_for(error))
    } else {
        Ok(Watch(handle as usize))
    }
}

fn error_for(code: i32) -> String {
    match code {
        1 | 2 => {
            let setting = if code == 1 {
                "输入监控"
            } else {
                "辅助功能"
            };
            format!("请在「系统设置 → 隐私与安全性 → {setting}」中允许 DevKit。若更新后开关已打开仍出现此提示，请移除旧条目，重新添加「应用程序」里的 DevKit，然后完全退出并重新打开 DevKit。")
        }
        _ => "系统输入观察已中断，请重新开启全局展开。".into(),
    }
}

// Native calls this only while the synchronous Rust call owns the borrowed predicate.
extern "C" fn check_revision(ctx: *mut c_void) -> bool {
    unsafe { (&*ctx.cast::<&dyn Fn() -> bool>())() }
}

pub(super) fn is_current(target: &Target, trigger: &str, valid: &dyn Fn() -> bool) -> bool {
    let mut caret = -1;
    let mut text_verified = false;
    let same = unsafe {
        dk_mac_current(
            target.pid,
            target.focus.0,
            trigger.as_ptr(),
            trigger.len(),
            &mut caret,
            target.focus_mode,
            &mut text_verified,
            (&valid as *const &dyn Fn() -> bool).cast_mut().cast(),
            check_revision,
        )
    };
    let observed = VerifiedCaret {
        position: caret,
        text_verified,
    };
    same && target.verified.get_or_init(|| observed) == &observed
}

pub(super) fn replace(
    _: &tauri::AppHandle,
    target: &Target,
    trigger: &str,
    text: &str,
    valid: &dyn Fn() -> bool,
) -> Result<(), String> {
    let verified = target.verified.get().ok_or("缺少原始光标位置")?;
    let result = unsafe {
        dk_mac_replace(
            target.pid,
            target.focus.0,
            verified.position,
            trigger.as_ptr(),
            trigger.len(),
            text.as_ptr(),
            text.len(),
            (&valid as *const &dyn Fn() -> bool).cast_mut().cast(),
            check_revision,
            if verified.text_verified {
                REQUIRE_SUFFIX
            } else {
                target.focus_mode
            },
        )
    };
    match result {
        0 | 1 => Ok(()),
        _ => Err("系统未完成文本替换，请检查当前输入框。".into()),
    }
}
