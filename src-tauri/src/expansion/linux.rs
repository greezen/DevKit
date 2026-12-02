// XInput2 observes only while enabled. Outside a candidate we inspect only keys
// which can produce ':' on the active keyboard map. XTest pastes a single payload.
use super::{Engine, Key};
use crate::snippets::trigger;
use std::{
    error::Error,
    net::Shutdown,
    os::{fd::AsRawFd, unix::net::UnixStream},
    ptr::{self, NonNull},
    sync::{mpsc, Arc},
    thread,
    time::Duration,
};
use tauri::{AppHandle, Manager};
use x11_dl::xlib;
use x11rb::{
    connection::Connection,
    protocol::{
        xinput::{self, ConnectionExt as _},
        xkb::{self, ConnectionExt as _},
        xproto::{self, AtomEnum, ConnectionExt as _, Window},
        xtest::ConnectionExt as _,
        Event,
    },
    rust_connection::RustConnection,
};

type XResult<T> = Result<T, Box<dyn Error>>;
const SHIFT: u16 = 1;
const CONTROL: u16 = 4;
const ALT: u16 = 8;
const SUPER: u16 = 64;
const BACKSPACE: u32 = 0xff08;

fn keysym_trigger(keysym: u32) -> Option<u8> {
    // X11 encodes full-width forms as Unicode keysyms; e.g. U+FF1A is 0x0100ff1a.
    let codepoint = match keysym {
        0x00..=0x7f => keysym,
        0x0100_0000..=0x0110_ffff => keysym - 0x0100_0000,
        _ => return None,
    };
    char::from_u32(codepoint).and_then(trigger::ascii)
}

#[derive(Debug, Clone, Eq, PartialEq)]
pub(super) struct Target {
    window: Window,
    terminal: bool,
}

pub(super) fn supported() -> Result<(), String> {
    if std::env::var_os("WAYLAND_DISPLAY").is_some()
        || std::env::var("XDG_SESSION_TYPE").is_ok_and(|v| v.eq_ignore_ascii_case("wayland"))
    {
        return Err(
            "Wayland 桌面限制全局键盘访问。请登录 X11 会话使用自动展开，或在短语面板复制。".into(),
        );
    }
    if std::env::var_os("DISPLAY").is_none() {
        return Err("没有可用的 X11 桌面会话。".into());
    }
    Ok(())
}

struct Keyboard {
    xlib: xlib::Xlib,
    display: NonNull<xlib::Display>,
    colon_keys: Vec<u8>,
    // Only modifier keys are tracked. Ordinary key history is never retained.
    mod_keys: Vec<(u8, u16, bool)>,
}

impl Keyboard {
    fn open(conn: &RustConnection) -> XResult<Self> {
        let setup = conn.setup();
        let count = setup.max_keycode - setup.min_keycode + 1;
        let keys = conn
            .get_keyboard_mapping(setup.min_keycode, count)?
            .reply()?;
        let colon_keys = keys
            .keysyms
            .chunks(usize::from(keys.keysyms_per_keycode))
            .enumerate()
            .filter(|(_, symbols)| symbols.iter().any(|&sym| keysym_trigger(sym) == Some(b':')))
            .map(|(i, _)| setup.min_keycode + i as u8)
            .collect();
        let map = conn.get_modifier_mapping()?.reply()?;
        let down = conn.query_keymap()?.reply()?.keys;
        let mut mod_keys = Vec::new();
        for (i, group) in map
            .keycodes
            .chunks(usize::from(map.keycodes_per_modifier()).max(1))
            .enumerate()
        {
            for &key in group.iter().filter(|&&k| k != 0) {
                mod_keys.push((
                    key,
                    1 << i,
                    down[usize::from(key / 8)] & (1 << (key % 8)) != 0,
                ));
            }
        }
        let xlib = xlib::Xlib::open()?;
        // This connection and the XKB layout cache live exclusively on the watcher thread.
        let display = NonNull::new(unsafe { (xlib.XOpenDisplay)(ptr::null()) })
            .ok_or("无法打开 XKB 显示连接")?;
        Ok(Self {
            xlib,
            display,
            colon_keys,
            mod_keys,
        })
    }

    fn modifier(&mut self, key: u8, pressed: bool) -> u16 {
        let mut mask = 0;
        for (code, bit, held) in &mut self.mod_keys {
            if *code == key {
                *held = pressed;
                mask |= *bit;
            }
        }
        mask
    }

    fn symbol(&self, conn: &RustConnection, code: u8) -> XResult<u32> {
        let state = conn.xkb_get_state(xkb::ID::USE_CORE_KBD.into())?.reply()?;
        let mut mask = u16::from(state.locked_mods) | u16::from(state.latched_mods);
        for &(_, bit, held) in &self.mod_keys {
            if held {
                mask |= bit;
            }
        }
        if mask & (CONTROL | ALT | SUPER) != 0 {
            return Ok(0);
        }
        // XkbBuildCoreState encodes the layout group in bits 13..14.
        let core_state = u32::from(mask) | (u32::from(state.group) << 13);
        let mut consumed = 0;
        let mut sym = 0;
        unsafe {
            (self.xlib.XkbLookupKeySym)(
                self.display.as_ptr(),
                code,
                core_state,
                &mut consumed,
                &mut sym,
            );
        }
        Ok(sym as u32)
    }
}
impl Drop for Keyboard {
    fn drop(&mut self) {
        unsafe {
            (self.xlib.XCloseDisplay)(self.display.as_ptr());
        }
    }
}

fn target(conn: &RustConnection, pid_atom: u32) -> XResult<Option<Target>> {
    let window = conn.get_input_focus()?.reply()?.focus;
    if window <= 1
        || conn
            .setup()
            .roots
            .iter()
            .any(|screen| screen.root == window)
    {
        return Ok(None);
    }
    let mut parent = window;
    let mut terminal = false;
    while parent > 1 {
        let pid = conn
            .get_property(false, parent, pid_atom, AtomEnum::CARDINAL, 0, 1)?
            .reply()?;
        if pid.value32().and_then(|mut v| v.next()) == Some(std::process::id()) {
            return Ok(None);
        }
        let class = conn
            .get_property(false, parent, AtomEnum::WM_CLASS, AtomEnum::STRING, 0, 128)?
            .reply()?;
        let class = String::from_utf8_lossy(&class.value).to_ascii_lowercase();
        terminal |= ["terminal", "alacritty", "kitty", "konsole", "wezterm"]
            .iter()
            .any(|s| class.contains(s));
        let tree = conn.query_tree(parent)?.reply()?;
        if tree.parent == tree.root || tree.parent == 0 {
            break;
        }
        parent = tree.parent;
    }
    Ok(Some(Target { window, terminal }))
}

pub(super) struct Watch {
    wake: UnixStream,
    worker: Option<thread::JoinHandle<()>>,
}
impl Drop for Watch {
    fn drop(&mut self) {
        let _ = self.wake.shutdown(Shutdown::Both);
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
    }
}

pub(super) fn start(engine: Arc<Engine>, _prompt: bool) -> Result<Watch, String> {
    supported()?;
    let (wake, stop) = UnixStream::pair().map_err(|e| e.to_string())?;
    let (ready, started) = mpsc::sync_channel(1);
    let worker = thread::Builder::new()
        .name("devkit-x11-snippets".into())
        .spawn(move || {
            if let Err(error) = observe(&engine, stop, &ready) {
                let reason = format!("X11 自动展开不可用：{error}");
                let _ = ready.try_send(Err(reason.clone()));
                engine.failed(reason);
            }
        })
        .map_err(|e| e.to_string())?;
    let watch = Watch {
        wake,
        worker: Some(worker),
    };
    started.recv().map_err(|e| e.to_string())??;
    Ok(watch)
}

fn observe(
    engine: &Arc<Engine>,
    stop: UnixStream,
    ready: &mpsc::SyncSender<Result<(), String>>,
) -> XResult<()> {
    let (conn, screen) = x11rb::connect(None)?;
    let root = conn.setup().roots[screen].root;
    conn.xinput_xi_query_version(2, 0)?.reply()?;
    conn.xtest_get_version(2, 2)?.reply()?;
    if !conn.xkb_use_extension(1, 0)?.reply()?.supported {
        return Err("XKB 不可用".into());
    }
    // An XKB client receives layout changes via XKB notifications. Refresh both the
    // eligible colon keys and Xlib's cached map when a layout is changed at runtime.
    let map_parts = xkb::MapPart::KEY_SYMS
        | xkb::MapPart::KEY_TYPES
        | xkb::MapPart::MODIFIER_MAP
        | xkb::MapPart::VIRTUAL_MODS
        | xkb::MapPart::VIRTUAL_MOD_MAP;
    conn.xkb_select_events(
        xkb::ID::USE_CORE_KBD.into(),
        xkb::EventType::default(),
        xkb::EventType::NEW_KEYBOARD_NOTIFY | xkb::EventType::MAP_NOTIFY,
        map_parts,
        map_parts,
        &xkb::SelectEventsAux::default(),
    )?
    .check()?;
    let mask = xinput::XIEventMask::RAW_KEY_PRESS
        | xinput::XIEventMask::RAW_KEY_RELEASE
        | xinput::XIEventMask::RAW_BUTTON_PRESS;
    conn.xinput_xi_select_events(
        root,
        &[xinput::EventMask {
            deviceid: xinput::Device::ALL_MASTER.into(),
            mask: vec![mask],
        }],
    )?
    .check()?;
    conn.change_window_attributes(
        root,
        &xproto::ChangeWindowAttributesAux::new().event_mask(xproto::EventMask::PROPERTY_CHANGE),
    )?
    .check()?;
    let active = conn
        .intern_atom(false, b"_NET_ACTIVE_WINDOW")?
        .reply()?
        .atom;
    let pid = conn.intern_atom(false, b"_NET_WM_PID")?.reply()?.atom;
    let mut keyboard = Keyboard::open(&conn)?;
    let mut watched_window = None;
    ready.send(Ok(()))?;
    let mut fds = [
        libc::pollfd {
            fd: conn.stream().as_raw_fd(),
            events: libc::POLLIN,
            revents: 0,
        },
        libc::pollfd {
            fd: stop.as_raw_fd(),
            events: libc::POLLIN,
            revents: 0,
        },
    ];
    loop {
        while let Some(event) = conn.poll_for_event()? {
            match event {
                Event::XinputRawButtonPress(_) => engine.interrupt(),
                Event::PropertyNotify(event) if event.atom == active => engine.interrupt(),
                Event::FocusOut(event) if Some(event.event) == watched_window => engine.interrupt(),
                Event::MappingNotify(_)
                | Event::XkbMapNotify(_)
                | Event::XkbNewKeyboardNotify(_) => {
                    engine.interrupt();
                    keyboard = Keyboard::open(&conn)?;
                }
                Event::XinputRawKeyRelease(event) => {
                    keyboard.modifier(event.detail as u8, false);
                }
                Event::XinputRawKeyPress(event) => {
                    let code = event.detail as u8;
                    let modifier = keyboard.modifier(code, true);
                    if modifier != 0 {
                        if modifier != SHIFT {
                            engine.interrupt();
                        }
                        continue;
                    }
                    if !engine.tracking() && !keyboard.colon_keys.contains(&code) {
                        engine.interrupt();
                        continue;
                    }
                    let sym = keyboard.symbol(&conn, code)?;
                    let key = if sym == BACKSPACE {
                        Key::Backspace
                    } else if let Some(byte) = keysym_trigger(sym) {
                        Key::Ascii(byte)
                    } else {
                        engine.interrupt();
                        continue;
                    };
                    // A just-destroyed focus window is normal when switching applications.
                    match target(&conn, pid) {
                        Ok(Some(focus)) => {
                            // Catch a focus change even when the user switches back before
                            // a script finishes or the desktop has no EWMH window manager.
                            if watched_window != Some(focus.window) {
                                if let Some(old) = watched_window.take() {
                                    let mask = xproto::ChangeWindowAttributesAux::new()
                                        .event_mask(xproto::EventMask::NO_EVENT);
                                    let _ = conn.change_window_attributes(old, &mask)?.check();
                                }
                                let mask = xproto::ChangeWindowAttributesAux::new()
                                    .event_mask(xproto::EventMask::FOCUS_CHANGE);
                                if conn
                                    .change_window_attributes(focus.window, &mask)?
                                    .check()
                                    .is_err()
                                {
                                    engine.interrupt();
                                    continue;
                                }
                                watched_window = Some(focus.window);
                            }
                            engine.key(focus, key);
                        }
                        _ => engine.interrupt(),
                    }
                }
                _ => {}
            }
        }
        // poll waits for X events or explicit shutdown, with no idle polling timer.
        let count = unsafe { libc::poll(fds.as_mut_ptr(), fds.len() as _, -1) };
        if count < 0 {
            let err = std::io::Error::last_os_error();
            if err.kind() == std::io::ErrorKind::Interrupted {
                continue;
            }
            return Err(err.into());
        }
        if fds[1].revents != 0 {
            return Ok(());
        }
        if fds[0].revents & (libc::POLLERR | libc::POLLHUP | libc::POLLNVAL) != 0 {
            return Err("X11 连接已关闭".into());
        }
    }
}

pub(super) fn is_current(expected: &Target, _trigger: &str) -> bool {
    x11rb::connect(None)
        .ok()
        .and_then(|(conn, _)| {
            let pid = conn
                .intern_atom(false, b"_NET_WM_PID")
                .ok()?
                .reply()
                .ok()?
                .atom;
            target(&conn, pid).ok().flatten()
        })
        .as_ref()
        == Some(expected)
}

pub(super) fn replace(
    app: &AppHandle,
    expected: &Target,
    trigger: &str,
    text: &str,
    valid: &dyn Fn() -> bool,
) -> Result<(), String> {
    insert(app, expected, trigger.chars().count(), text, valid)
        .map_err(|e| format!("X11 展开失败：{e}"))
}

fn insert(
    app: &AppHandle,
    expected: &Target,
    length: usize,
    text: &str,
    valid: &dyn Fn() -> bool,
) -> XResult<()> {
    let (conn, screen) = x11rb::connect(None)?;
    let root = conn.setup().roots[screen].root;
    let pid = conn.intern_atom(false, b"_NET_WM_PID")?.reply()?.atom;
    let setup = conn.setup();
    let mapping = conn
        .get_keyboard_mapping(setup.min_keycode, setup.max_keycode - setup.min_keycode + 1)?
        .reply()?;
    let keycode = |sym| -> XResult<u8> {
        let pos = mapping
            .keysyms
            .chunks(usize::from(mapping.keysyms_per_keycode))
            .position(|s| s.first() == Some(&sym))
            .ok_or("当前键盘布局缺少粘贴或删除按键")?;
        Ok(setup.min_keycode + pos as u8)
    };
    let back = keycode(BACKSPACE)?;
    let ctrl = keycode(0xffe3)?;
    let shift = keycode(0xffe1)?;
    let v = keycode(b'v' as u32)?;
    for _ in 0..50 {
        if !valid() {
            return Ok(());
        }
        if u16::from(conn.query_pointer(root)?.reply()?.mask) & (SHIFT | CONTROL | ALT | SUPER) == 0
        {
            break;
        }
        thread::sleep(Duration::from_millis(10));
    }
    if target(&conn, pid)?.as_ref() != Some(expected) || !valid() {
        return Ok(());
    }
    if u16::from(conn.query_pointer(root)?.reply()?.mask) & (SHIFT | CONTROL | ALT | SUPER) != 0 {
        return Err("请松开修饰键后重试".into());
    }
    if !text.is_empty() {
        crate::clipboard::copy_text(app.state(), text.to_owned())?;
    }
    if target(&conn, pid)?.as_ref() != Some(expected) || !valid() {
        return Ok(());
    }
    // Submit one ordered batch. Pasting content generates no keystrokes for its
    // characters, so a replacement containing another shortcut cannot recurse.
    let send = |key, down| {
        conn.xtest_fake_input(
            if down {
                xproto::KEY_PRESS_EVENT
            } else {
                xproto::KEY_RELEASE_EVENT
            },
            key,
            0,
            root,
            0,
            0,
            0,
        )
    };
    for _ in 0..length {
        send(back, true)?;
        send(back, false)?;
    }
    if !text.is_empty() {
        send(ctrl, true)?;
        if expected.terminal {
            send(shift, true)?;
        }
        send(v, true)?;
        send(v, false)?;
        if expected.terminal {
            send(shift, false)?;
        }
        send(ctrl, false)?;
    }
    conn.flush()?;
    conn.get_input_focus()?.reply()?;
    Ok(())
}
