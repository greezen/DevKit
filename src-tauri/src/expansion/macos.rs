use super::{Engine, Key};
use std::{
    ffi::c_void,
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc, Arc, OnceLock,
    },
    thread,
};

unsafe extern "C" {
    fn dk_mac_watch(
        ctx: *mut c_void,
        prompt: bool,
        tracking: extern "C" fn(*mut c_void) -> bool,
        running: extern "C" fn(*mut c_void) -> bool,
        ready: extern "C" fn(*mut c_void, i32),
        key: extern "C" fn(*mut c_void, i32, i32, usize),
    ) -> i32;
    fn dk_mac_current(
        pid: i32,
        focus: usize,
        prefix: *const u8,
        size: usize,
        caret: *mut i64,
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
    caret: Arc<OnceLock<i64>>,
}
impl PartialEq for Target {
    fn eq(&self, other: &Self) -> bool {
        self.pid == other.pid && unsafe { dk_ax_equal(self.focus.0, other.focus.0) }
    }
}
impl Eq for Target {}

struct Context {
    engine: Arc<Engine>,
    running: Arc<AtomicBool>,
    ready: mpsc::Sender<i32>,
    registered: AtomicBool,
}

// The watch thread owns Context for the entire synchronous call to dk_mac_watch.
fn context<'a>(ctx: *mut c_void) -> &'a Context {
    unsafe { &*ctx.cast::<Context>() }
}
extern "C" fn tracking(ctx: *mut c_void) -> bool {
    context(ctx).engine.tracking()
}
extern "C" fn running(ctx: *mut c_void) -> bool {
    context(ctx).running.load(Ordering::Acquire)
}
extern "C" fn ready(ctx: *mut c_void, result: i32) {
    context(ctx)
        .registered
        .store(result == 0, Ordering::Release);
    let _ = context(ctx).ready.send(result);
}
extern "C" fn key(ctx: *mut c_void, event: i32, pid: i32, focus: usize) {
    let engine = &context(ctx).engine;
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
            caret: Arc::default(),
        },
        key,
    );
}

pub(super) struct Watch {
    running: Arc<AtomicBool>,
    thread: Option<thread::JoinHandle<()>>,
}
impl Drop for Watch {
    fn drop(&mut self) {
        self.running.store(false, Ordering::Release);
        if let Some(handle) = self.thread.take() {
            let _ = handle.join();
        }
    }
}

pub(super) fn supported() -> Result<(), String> {
    Ok(())
}

pub(super) fn start(engine: Arc<Engine>, prompt: bool) -> Result<Watch, String> {
    let running_flag = Arc::new(AtomicBool::new(true));
    let (sender, receiver) = mpsc::channel();
    let mut ctx = Context {
        engine,
        running: running_flag.clone(),
        ready: sender,
        registered: AtomicBool::new(false),
    };
    let handle = thread::Builder::new()
        .name("devkit-expansion".into())
        .spawn(move || {
            let code = unsafe {
                dk_mac_watch(
                    (&mut ctx as *mut Context).cast(),
                    prompt,
                    tracking,
                    running,
                    ready,
                    key,
                )
            };
            if code != 0
                && ctx.registered.load(Ordering::Acquire)
                && ctx.running.load(Ordering::Acquire)
            {
                ctx.engine.failed(error_for(code));
            }
        })
        .map_err(|err| err.to_string())?;
    let watch = Watch {
        running: running_flag,
        thread: Some(handle),
    };
    match receiver.recv().map_err(|err| err.to_string())? {
        0 => Ok(watch),
        code => Err(error_for(code)),
    }
}

fn error_for(code: i32) -> String {
    match code {
        1 => "请在系统设置的「隐私与安全性 → 输入监控」中允许 DevKit，重启后再开启。".into(),
        2 => "请在系统设置的「隐私与安全性 → 辅助功能」中允许 DevKit，再开启全局展开。".into(),
        _ => "系统输入观察已中断，请重新开启全局展开。".into(),
    }
}

pub(super) fn is_current(target: &Target, trigger: &str) -> bool {
    let mut caret = -1;
    let same = unsafe {
        dk_mac_current(
            target.pid,
            target.focus.0,
            trigger.as_ptr(),
            trigger.len(),
            &mut caret,
        )
    };
    same && *target.caret.get_or_init(|| caret) == caret
}

pub(super) fn replace(
    _: &tauri::AppHandle,
    target: &Target,
    trigger: &str,
    text: &str,
    valid: &dyn Fn() -> bool,
) -> Result<(), String> {
    extern "C" fn check(ctx: *mut c_void) -> bool {
        unsafe { (&*ctx.cast::<&dyn Fn() -> bool>())() }
    }
    let result = unsafe {
        dk_mac_replace(
            target.pid,
            target.focus.0,
            *target.caret.get().ok_or("缺少原始光标位置")?,
            trigger.as_ptr(),
            trigger.len(),
            text.as_ptr(),
            text.len(),
            (&valid as *const &dyn Fn() -> bool).cast_mut().cast(),
            check,
        )
    };
    match result {
        0 | 1 => Ok(()),
        _ => Err("系统未完成文本替换，请检查当前输入框。".into()),
    }
}
