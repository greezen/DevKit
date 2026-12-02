use super::{Engine, Key};
use crate::snippets::trigger;
use std::{
    cell::RefCell,
    io,
    mem::size_of,
    ptr::{null, null_mut},
    sync::{mpsc, Arc, OnceLock},
    thread,
    time::Duration,
};
use windows::Win32::{
    System::{Com::*, Ole::*},
    UI::Accessibility::{
        CUIAutomation8, IUIAutomation2, IUIAutomationElement, IUIAutomationTextPattern,
        TextPatternRangeEndpoint_End, TextPatternRangeEndpoint_Start, TextUnit_Character,
        UIA_TextPatternId,
    },
};
use windows_sys::Win32::{
    Foundation::{LPARAM, LRESULT, WPARAM},
    System::{LibraryLoader::GetModuleHandleW, Threading::GetCurrentThreadId},
    UI::{Input::KeyboardAndMouse::*, WindowsAndMessaging::*},
};

const OWN_INPUT: usize = 0x444b5458;
thread_local! { static ENGINE: RefCell<Option<Arc<Engine>>> = const { RefCell::new(None) }; }

#[derive(Clone, PartialEq)]
struct Anchor {
    runtime_id: Vec<i32>,
    caret: Option<[i32; 4]>,
}

#[derive(Clone)]
pub(super) struct Target {
    window: usize,
    control: usize,
    pid: u32,
    thread: u32,
    caret: Option<[i32; 4]>,
    // Runtime IDs distinguish focused HTML/accessibility controls sharing one native HWND.
    anchor: Arc<OnceLock<Anchor>>,
}

impl PartialEq for Target {
    fn eq(&self, other: &Self) -> bool {
        (self.window, self.control, self.pid) == (other.window, other.control, other.pid)
    }
}
impl Eq for Target {}

fn foreground() -> Option<Target> {
    unsafe {
        let window = GetForegroundWindow();
        let mut pid = 0;
        let thread = GetWindowThreadProcessId(window, &mut pid);
        if window.is_null() || thread == 0 || pid == std::process::id() {
            return None;
        }
        let mut info = GUITHREADINFO {
            cbSize: size_of::<GUITHREADINFO>() as u32,
            ..Default::default()
        };
        if GetGUIThreadInfo(thread, &mut info) == 0 || info.hwndFocus.is_null() {
            return None;
        }
        Some(Target {
            window: window as usize,
            control: info.hwndFocus as usize,
            pid,
            thread,
            caret: (!info.hwndCaret.is_null()).then_some([
                info.rcCaret.left,
                info.rcCaret.top,
                info.rcCaret.right,
                info.rcCaret.bottom,
            ]),
            anchor: Arc::default(),
        })
    }
}

fn down(key: u16) -> bool {
    unsafe { GetAsyncKeyState(key.into()) < 0 }
}
fn shortcut_held() -> bool {
    [VK_CONTROL, VK_MENU, VK_LWIN, VK_RWIN]
        .into_iter()
        .any(down)
}

fn observe(engine: &Arc<Engine>, event: &KBDLLHOOKSTRUCT) {
    if event.dwExtraInfo == OWN_INPUT {
        return;
    }
    let vk = event.vkCode as u16;
    if matches!(vk, VK_SHIFT | VK_LSHIFT | VK_RSHIFT) {
        return;
    }
    if event.flags & LLKHF_INJECTED != 0 || shortcut_held() {
        engine.interrupt();
        return;
    }
    let Some(target) = foreground() else {
        engine.interrupt();
        return;
    };
    let layout = unsafe { GetKeyboardLayout(target.thread) };
    let tracking = engine.tracking();
    if !tracking {
        // Both colon widths can have their own physical key on the active layout.
        let is_colon_key = [':', '：'].into_iter().any(|symbol| {
            let key = unsafe { VkKeyScanExW(symbol as u16, layout) };
            key != -1 && (key as u16 & 0xff) == vk
        });
        if !is_colon_key {
            engine.interrupt();
            return;
        }
    }
    if tracking && vk == VK_BACK {
        engine.key(target, Key::Backspace);
        return;
    }
    let mut state = [0u8; 256];
    state[VK_SHIFT as usize] = if down(VK_SHIFT) { 0x80 } else { 0 };
    state[VK_CAPITAL as usize] = (unsafe { GetKeyState(VK_CAPITAL.into()) } & 1) as u8;
    let mut character = [0u16; 2];
    // Flag 4 leaves the user's dead-key composition state unchanged (Windows 10 1607+).
    let length = unsafe {
        ToUnicodeEx(
            event.vkCode,
            event.scanCode,
            state.as_ptr(),
            character.as_mut_ptr(),
            2,
            4,
            layout,
        )
    };
    if length == 1 {
        if let Some(byte) = char::from_u32(u32::from(character[0]))
            .and_then(trigger::ascii)
            .filter(|byte| tracking || *byte == b':')
        {
            engine.key(target, Key::Ascii(byte));
            return;
        }
    }
    engine.interrupt();
}

unsafe extern "system" fn keyboard(code: i32, msg: WPARAM, data: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32 && matches!(msg as u32, WM_KEYDOWN | WM_SYSKEYDOWN) {
        ENGINE.with_borrow(|engine| {
            if let Some(engine) = engine {
                observe(engine, unsafe { &*(data as *const KBDLLHOOKSTRUCT) });
            }
        });
    }
    unsafe { CallNextHookEx(null_mut(), code, msg, data) }
}

unsafe extern "system" fn mouse(code: i32, msg: WPARAM, data: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32
        && matches!(
            msg as u32,
            WM_LBUTTONDOWN | WM_RBUTTONDOWN | WM_MBUTTONDOWN | WM_XBUTTONDOWN
        )
    {
        ENGINE.with_borrow(|engine| {
            if let Some(engine) = engine {
                engine.interrupt();
            }
        });
    }
    unsafe { CallNextHookEx(null_mut(), code, msg, data) }
}

pub(super) struct Watch {
    id: u32,
    handle: Option<thread::JoinHandle<()>>,
}
impl Drop for Watch {
    fn drop(&mut self) {
        unsafe {
            PostThreadMessageW(self.id, WM_QUIT, 0, 0);
        }
        if let Some(handle) = self.handle.take() {
            let _ = handle.join();
        }
    }
}
pub(super) fn supported() -> Result<(), String> {
    Ok(())
}

pub(super) fn start(engine: Arc<Engine>, _: bool) -> Result<Watch, String> {
    let (sender, receiver) = mpsc::channel();
    let handle = thread::Builder::new()
        .name("devkit-expansion".into())
        .spawn(move || unsafe {
            let mut msg = MSG::default();
            PeekMessageW(&mut msg, null_mut(), 0, 0, PM_NOREMOVE);
            ENGINE.set(Some(engine.clone()));
            let module = GetModuleHandleW(null());
            let keys = SetWindowsHookExW(WH_KEYBOARD_LL, Some(keyboard), module, 0);
            let clicks = SetWindowsHookExW(WH_MOUSE_LL, Some(mouse), module, 0);
            if keys.is_null() || clicks.is_null() {
                let _ = sender.send(Err(format!(
                    "无法启用系统展开：{}",
                    io::Error::last_os_error()
                )));
            } else if sender.send(Ok(GetCurrentThreadId())).is_ok() {
                loop {
                    match GetMessageW(&mut msg, null_mut(), 0, 0) {
                        -1 => {
                            engine.failed("系统输入服务已断开，请重新开启。".into());
                            break;
                        }
                        0 => break,
                        _ => {
                            TranslateMessage(&msg);
                            DispatchMessageW(&msg);
                        }
                    }
                }
            }
            if !keys.is_null() {
                UnhookWindowsHookEx(keys);
            }
            if !clicks.is_null() {
                UnhookWindowsHookEx(clicks);
            }
            ENGINE.set(None);
        })
        .map_err(|err| err.to_string())?;
    let id = receiver.recv().map_err(|err| err.to_string())??;
    Ok(Watch {
        id,
        handle: Some(handle),
    })
}

// Inspect at most the configured trigger immediately preceding a collapsed caret.
unsafe fn trigger_at_caret(focused: &IUIAutomationElement, trigger: &str) -> bool {
    let pattern =
        match unsafe { focused.GetCurrentPatternAs::<IUIAutomationTextPattern>(UIA_TextPatternId) }
        {
            Ok(pattern) => pattern,
            Err(err) => {
                use windows::Win32::{
                    Foundation::{E_NOINTERFACE, E_NOTIMPL, S_OK},
                    UI::Accessibility::UIA_E_NOTSUPPORTED,
                };
                // A null result (S_OK) or unsupported pattern uses native caret + runtime ID instead.
                // A disconnected or timed-out provider cannot attest to the original text field.
                let code = err.code();
                return matches!(code, S_OK | E_NOINTERFACE | E_NOTIMPL)
                    || code.0 as u32 == UIA_E_NOTSUPPORTED;
            }
        };
    let matches = || unsafe {
        let selection = pattern.GetSelection().ok()?;
        if selection.Length().ok()? != 1 {
            return Some(false);
        }
        let range = selection.GetElement(0).ok()?;
        if range
            .CompareEndpoints(
                TextPatternRangeEndpoint_Start,
                &range,
                TextPatternRangeEndpoint_End,
            )
            .ok()?
            != 0
        {
            return Some(false);
        }
        let count = trigger.chars().count() as i32;
        if range
            .MoveEndpointByUnit(TextPatternRangeEndpoint_Start, TextUnit_Character, -count)
            .ok()?
            != -count
        {
            return Some(false);
        }
        let before = range.GetText(count).ok()?;
        // An IME can commit a full-width glyph for a key that ToUnicodeEx reported as ASCII.
        Some(matches_trigger(&before, trigger))
    };
    matches().unwrap_or(false)
}

fn matches_trigger(before: &[u16], canonical: &str) -> bool {
    before.len() == canonical.len()
        && before.iter().zip(canonical.bytes()).all(|(&unit, byte)| {
            char::from_u32(u32::from(unit)).and_then(trigger::ascii) == Some(byte)
        })
}

unsafe fn runtime_id(trigger: &str) -> Option<Vec<i32>> {
    let automation: IUIAutomation2 =
        unsafe { CoCreateInstance(&CUIAutomation8, None, CLSCTX_INPROC_SERVER).ok()? };
    unsafe {
        automation.SetConnectionTimeout(350).ok()?;
        automation.SetTransactionTimeout(350).ok()?;
    }
    let focused = unsafe { automation.GetFocusedElement().ok()? };
    if unsafe {
        focused.CurrentIsPassword().ok()?.as_bool() || !trigger_at_caret(&focused, trigger)
    } {
        return None;
    }
    let array = unsafe { focused.GetRuntimeId().ok()? };
    if array.is_null() {
        return None;
    }
    let read = || unsafe {
        if SafeArrayGetDim(array) != 1 || SafeArrayGetElemsize(array) != 4 {
            return None;
        }
        let count = SafeArrayGetUBound(array, 1).ok()? - SafeArrayGetLBound(array, 1).ok()? + 1;
        if !(1..=256).contains(&count) {
            return None;
        }
        let mut data = null_mut();
        SafeArrayAccessData(array, &mut data).ok()?;
        let id = (!data.is_null())
            .then(|| std::slice::from_raw_parts(data.cast::<i32>(), count as usize).to_vec());
        let _ = SafeArrayUnaccessData(array);
        id
    };
    let result = read();
    let _ = unsafe { SafeArrayDestroy(array) };
    result
}

pub(super) fn is_current(target: &Target, trigger: &str) -> bool {
    let Some(before) = foreground() else {
        return false;
    };
    if &before != target {
        return false;
    }
    // COM calls run outside the low-level hook, where a slow browser provider cannot block the keyboard.
    let init = unsafe { CoInitializeEx(None, COINIT_MULTITHREADED) };
    let actual = unsafe { runtime_id(trigger) };
    if init.is_ok() {
        unsafe {
            CoUninitialize();
        }
    }
    let Some(actual) = actual else {
        return false;
    };
    let Some(after) = foreground() else {
        return false;
    };
    let anchor = Anchor {
        runtime_id: actual,
        caret: after.caret,
    };
    &after == target
        && after.caret == before.caret
        && target.anchor.get_or_init(|| anchor.clone()) == &anchor
}

fn push_key(inputs: &mut Vec<INPUT>, key: u16, scan: u16, flags: u32) {
    for phase in [0, KEYEVENTF_KEYUP] {
        inputs.push(INPUT {
            r#type: INPUT_KEYBOARD,
            Anonymous: INPUT_0 {
                ki: KEYBDINPUT {
                    wVk: key,
                    wScan: scan,
                    dwFlags: flags | phase,
                    dwExtraInfo: OWN_INPUT,
                    time: 0,
                },
            },
        });
    }
}

pub(super) fn replace(
    _: &tauri::AppHandle,
    target: &Target,
    trigger: &str,
    text: &str,
    valid: &dyn Fn() -> bool,
) -> Result<(), String> {
    let mut inputs = Vec::new();
    for _ in trigger.chars() {
        push_key(&mut inputs, VK_BACK, 0, 0);
    }
    for unit in text.encode_utf16() {
        push_key(&mut inputs, 0, unit, KEYEVENTF_UNICODE);
    }
    // Wait briefly if the final character needed Shift, so a physical modifier does not alter the edit.
    for _ in 0..40 {
        if !valid() || !down(VK_SHIFT) {
            break;
        }
        thread::sleep(Duration::from_millis(10));
    }
    if !valid() || shortcut_held() || down(VK_SHIFT) || !is_current(target, trigger) || !valid() {
        return Ok(());
    }
    // A single SendInput batch keeps native events contiguous. Each marked event is ignored by our hook.
    let count = unsafe {
        SendInput(
            inputs.len() as u32,
            inputs.as_ptr(),
            size_of::<INPUT>() as i32,
        )
    };
    if count as usize != inputs.len() {
        return Err("系统未完成替换。请确认目标窗口与 DevKit 权限级别相同。".into());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::matches_trigger;

    #[test]
    fn compares_the_actual_utf16_suffix_at_the_caret() {
        let check = |s: &str| matches_trigger(&s.encode_utf16().collect::<Vec<_>>(), ":aB_9-");
        assert!(check("：ａＢ＿９－"));
        assert!(check(":ａB＿9-"));
        assert!(!check("：ＡＢ＿９－"));
        assert!(!check("：ａＢ＿９—"));
        assert!(!check("前：ａＢ＿９－"));
        assert!(!check("：ａＢ＿９"));
    }
}
