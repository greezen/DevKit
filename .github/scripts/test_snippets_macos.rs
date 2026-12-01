// Feed the Objective-C monitor's decoded keys into the same matcher as the desktop application.
#[path = "../../src-tauri/src/expansion/matcher.rs"]
mod matcher;

enum Key {
    Ascii(u8),
    Backspace,
}

use matcher::{Matcher, Rule};

#[no_mangle]
extern "C" fn fixture_matcher() -> *mut Matcher<i32> {
    Box::into_raw(Box::new(Matcher::new(vec![Rule {
        id: "digits".into(),
        trigger: ":ttt".into(),
    }])))
}

#[no_mangle]
unsafe extern "C" fn fixture_tracking(matcher: *mut Matcher<i32>) -> bool {
    (*matcher).tracking()
}

#[no_mangle]
unsafe extern "C" fn fixture_key(matcher: *mut Matcher<i32>, pid: i32, value: i32) -> bool {
    let key = match value {
        -2 => Key::Backspace,
        0..=127 => Key::Ascii(value as u8),
        _ => {
            (*matcher).reset();
            return false;
        }
    };
    (*matcher)
        .advance(pid, key)
        .is_some_and(|rule| rule.id == "digits")
}

#[no_mangle]
unsafe extern "C" fn fixture_drop(matcher: *mut Matcher<i32>) {
    drop(Box::from_raw(matcher));
}
