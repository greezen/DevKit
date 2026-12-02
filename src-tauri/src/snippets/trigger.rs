/// Map a single supported trigger character to its half-width spelling, preserving case.
pub(crate) fn ascii(c: char) -> Option<u8> {
    let code = match c {
        '！'..='～' => c as u32 - 0xfee0,
        _ => c as u32,
    };
    let byte = u8::try_from(code).ok()?;
    (byte.is_ascii_alphanumeric() || matches!(byte, b':' | b'_' | b'-')).then_some(byte)
}

pub(super) fn normalize(value: &mut String) {
    if !value.is_ascii() {
        *value = value
            .chars()
            .map(|c| ascii(c).map_or(c, char::from))
            .collect();
    }
}
