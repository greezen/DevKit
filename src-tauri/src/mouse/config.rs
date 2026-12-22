//! The same JSON goes to the web view and the native event handler. Validate the
//! actual JSON types before passing them to NSDictionary (notably null vs nil).
use std::collections::HashSet;
use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::path::Path;

use serde_json::Value;
use tempfile::NamedTempFile;

const MAX_BYTES: usize = 4 * 1024 * 1024;
const MAX_SCRIPT_BYTES: usize = 64 * 1024;

fn list<'a>(obj: &'a Value, key: &str) -> Result<&'a [Value], String> {
    obj[key]
        .as_array()
        .map(Vec::as_slice)
        .ok_or_else(|| format!("{key} 必须是列表"))
}

fn text<'a>(obj: &'a Value, key: &str, limit: usize) -> Result<&'a str, String> {
    obj[key]
        .as_str()
        .filter(|s| !s.contains('\0') && s.chars().count() <= limit)
        .ok_or_else(|| format!("{key} 必须是长度不超过 {limit} 的文本"))
}

fn flags(obj: &Value, keys: &[&str]) -> Result<(), String> {
    for key in keys {
        if !obj[*key].is_boolean() {
            return Err(format!("{key} 必须是布尔值"));
        }
    }
    Ok(())
}

fn integer(obj: &Value, key: &str, min: u64, max: u64) -> Result<u64, String> {
    obj[key]
        .as_u64()
        .filter(|n| (min..=max).contains(n))
        .ok_or_else(|| format!("{key} 必须是 {min} 到 {max} 之间的整数"))
}

fn number(obj: &Value, key: &str, min: f64, max: f64) -> Result<(), String> {
    if obj[key].as_f64().is_some_and(|n| (min..=max).contains(&n)) {
        Ok(())
    } else {
        Err(format!("{key} 必须在 {min} 到 {max} 之间"))
    }
}

fn validate_action(action: &Value, simulate: bool) -> Result<(), String> {
    let kind = text(action, "kind", 32)?;
    if simulate != (kind == "simulate") {
        return Err("模拟触摸板手势与动作必须配套使用".into());
    }
    if kind == "shortcut" || action.get("key").is_some() {
        integer(action, "key", 0, 127)?;
    }
    if kind == "shortcut" || action.get("modifiers").is_some() {
        integer(action, "modifiers", 0, 31)?;
    }
    let argument = if action.get("argument").is_some() {
        text(action, "argument", 4096)?
    } else {
        ""
    };
    if action.get("label").is_some() {
        text(action, "label", 256)?;
    }
    let value = text(action, "value", MAX_SCRIPT_BYTES)?;
    let valid = match kind {
        "preset" => {
            let needs_argument = matches!(value, "open" | "menuItem" | "text" | "customWindow");
            (!needs_argument || !argument.is_empty())
                && (1..=64).contains(&value.len())
                && value
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
        }
        "shortcut" => value.len() <= 256,
        "script" => !value.trim().is_empty() && value.len() <= MAX_SCRIPT_BYTES,
        "simulate" => matches!(
            value,
            "desktop" | "zoomRotate" | "smartZoom" | "scroll" | "navigate"
        ),
        _ => false,
    };
    if !valid {
        return Err("未知动作或动作参数无效，AppleScript 不得超过 64 KiB".into());
    }
    Ok(())
}

fn validate_rule(rule: &Value, apps: &HashSet<&str>) -> Result<(), String> {
    flags(rule, &["enabled", "cursor"])?;
    let app = text(rule, "app", 512)?;
    if !app.is_empty() && !apps.contains(app) {
        return Err("规则所属应用不在列表中".into());
    }
    text(rule, "note", 256)?;
    let button = integer(rule, "button", 0, 7)?;
    let modifiers = integer(rule, "modifiers", 0, 31)?;
    if button == 0 && modifiers == 0 {
        return Err("左键手势必须搭配修饰键".into());
    }
    let trigger = text(rule, "trigger", 32)?;
    let secondary = integer(rule, "secondary", 0, 7)?;
    if secondary != 0 && !matches!(trigger, "chord" | "wheel" | "scroll") {
        return Err("仅组合按键或组合滚轮可设置第二个按键".into());
    }
    let path = list(rule, "path")?;
    match trigger {
        "chord" if button != secondary => (),
        "wheel" if secondary < 4 => (),
        "scroll" if secondary < 4 && button == 2 => (),
        "draw" if (2..=256).contains(&path.len()) => {
            for point in path {
                if !point.as_array().is_some_and(|pair| {
                    pair.len() == 2
                        && pair
                            .iter()
                            .all(|v| v.as_f64().is_some_and(|n| n.abs() <= 1_000_000.0))
                }) {
                    return Err("绘图坐标无效".into());
                }
            }
        }
        "click" | "hold" | "simulate" | "down" | "up" => (),
        _ => return Err("手势类型、组合按键或绘图点数无效".into()),
    }
    if trigger != "draw" && !path.is_empty() {
        return Err("非绘图手势不能包含轨迹".into());
    }
    validate_action(&rule["action"], trigger == "simulate")
}

fn validate(config: &Value) -> Result<(), String> {
    flags(config, &["enabled"])?;
    let mut apps = HashSet::new();
    for app in list(config, "apps")? {
        let id = text(app, "id", 512)?;
        if id.is_empty() || !apps.insert(id) || text(app, "name", 512)?.trim().is_empty() {
            return Err("应用程序重复或缺少名称、标识".into());
        }
    }
    let rules = list(config, "rules")?;
    if rules.len() > 1024 {
        return Err("手势规则不能超过 1024 条".into());
    }
    let mut ids = HashSet::new();
    for (i, rule) in rules.iter().enumerate() {
        let id = text(rule, "id", 128)?;
        if id.is_empty() || !ids.insert(id) {
            return Err("手势 ID 为空或重复".into());
        }
        validate_rule(rule, &apps).map_err(|e| format!("第 {} 条手势：{e}", i + 1))?;
    }
    for entry in list(config, "blocked")? {
        text(entry, "app", 512)?;
        integer(entry, "button", 0, 7)?;
    }
    text(config, "lockedDevice", 512)?;
    for entry in list(config, "mappings")? {
        text(entry, "device", 512)?;
        integer(entry, "raw", 3, 65535)?;
        integer(entry, "button", 3, 7)?;
    }
    let tracking = &config["tracking"];
    flags(tracking, &["enabled", "linear"])?;
    number(tracking, "speed", 0.1, 5.0)?;
    let wheel = &config["wheel"];
    flags(wheel, &["smooth", "reverseX", "reverseY"])?;
    integer(wheel, "speed", 2, 9)?;
    for entry in list(wheel, "apps")? {
        text(entry, "app", 512)?;
        flags(entry, &["smooth"])?;
        integer(entry, "speed", 2, 9)?;
    }
    let drawing = &config["drawing"];
    flags(drawing, &["showTrail", "showHint", "onlyAssigned"])?;
    number(drawing, "threshold", 3.0, 80.0)?;
    number(drawing, "width", 1.0, 12.0)?;
    number(drawing, "hintDuration", 0.2, 3.0)?;
    let color = text(drawing, "color", 7)?;
    if !color
        .strip_prefix('#')
        .is_some_and(|hex| hex.len() == 6 && hex.bytes().all(|b| b.is_ascii_hexdigit()))
    {
        return Err("轨迹颜色必须使用 #RRGGBB 格式".into());
    }
    Ok(())
}

pub(super) fn load(path: &Path) -> Result<Option<Value>, String> {
    let file = match File::open(path) {
        Ok(file) => file,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(format!("无法打开鼠标手势配置：{e}")),
    };
    let mut bytes = Vec::new();
    file.take(MAX_BYTES as u64 + 1)
        .read_to_end(&mut bytes)
        .map_err(|e| format!("无法读取鼠标手势配置：{e}"))?;
    if bytes.len() > MAX_BYTES {
        return Err("鼠标手势配置不能超过 4 MiB".into());
    }
    let config: Value =
        serde_json::from_slice(&bytes).map_err(|e| format!("鼠标手势配置无效：{e}"))?;
    validate(&config)?;
    Ok(Some(config))
}

pub(super) fn save(path: &Path, config: &Value) -> Result<(), String> {
    validate(config)?;
    let bytes = serde_json::to_vec(config).map_err(|e| format!("无法编码鼠标手势配置：{e}"))?;
    if bytes.len() > MAX_BYTES {
        return Err("鼠标手势配置不能超过 4 MiB".into());
    }
    // Never overwrite a malformed file with fresh defaults.
    load(path)?;
    let dir = path.parent().ok_or("鼠标手势配置路径无效")?;
    fs::create_dir_all(dir).map_err(|e| format!("无法创建鼠标手势配置目录：{e}"))?;
    let mut tmp = NamedTempFile::new_in(dir).map_err(|e| format!("无法创建临时配置：{e}"))?;
    tmp.write_all(&bytes)
        .and_then(|_| tmp.as_file().sync_all())
        .map_err(|e| format!("写入鼠标手势配置失败：{e}"))?;
    tmp.persist(path)
        .map_err(|e| format!("替换鼠标手势配置失败：{e}"))?;
    #[cfg(unix)]
    if let Ok(directory) = File::open(dir) {
        let _ = directory.sync_all();
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn settings() -> Value {
        json!({
            "enabled": true,
            "apps": [{"id": "com.apple.finder", "name": "访达"}],
            "blocked": [{"app": "", "button": 1}],
            "mappings": [{"device": "", "raw": 65535, "button": 7}],
            "lockedDevice": "",
            "tracking": {"enabled": true, "linear": false, "speed": 0.1},
            "wheel": {"smooth": false, "reverseX": false, "reverseY": true, "speed": 5,
                      "apps": [{"app":"com.apple.finder","smooth":true,"speed":2}]},
            "drawing": {"threshold": 8, "width": 3, "color": "#08beEF", "hintDuration": 0.5,
                        "showTrail": true, "showHint": false, "onlyAssigned": true},
            "rules": [{
                "id": "one", "app": "", "enabled": true, "button": 2, "trigger": "draw",
                "secondary": 0, "modifiers": 0, "path": [[5.5, 10], [-25, 10]],
                "action": {"kind":"shortcut", "value":"←", "key":123, "modifiers":8},
                "cursor": true, "note": "前进"
            }]
        })
    }

    #[test]
    fn settings_round_trip_and_bad_update_preserves_file() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("config/mouse.json");
        assert!(load(&path).unwrap().is_none());
        let mut input = settings();
        save(&path, &input).unwrap();
        input["enabled"] = json!(false);
        save(&path, &input).unwrap();
        assert_eq!(load(&path).unwrap(), Some(input.clone()));
        let bytes = fs::read(&path).unwrap();
        input["rules"][0]["button"] = json!(0);
        assert!(save(&path, &input).is_err());
        assert_eq!(fs::read(&path).unwrap(), bytes);
        fs::write(&path, "[broken").unwrap();
        assert!(load(&path).is_err());
        assert!(save(&path, &settings()).is_err());
        assert_eq!(fs::read(&path).unwrap(), b"[broken");
    }

    #[test]
    fn application_rule_and_script_boundaries() {
        let mut input = settings();
        let rule = &mut input["rules"][0];
        rule["app"] = json!("com.apple.finder");
        rule["button"] = json!(0);
        rule["modifiers"] = json!(31);
        rule["action"] = json!({"kind":"script", "value":"😀".repeat(MAX_SCRIPT_BYTES / 4)});
        validate(&input).unwrap();
        input["rules"][0]["action"]["value"] = json!("😀".repeat(MAX_SCRIPT_BYTES / 4 + 1));
        assert!(validate(&input).is_err());
        input["rules"][0]["action"] = json!({"kind":"preset", "value":"closeWindow"});
        validate(&input).unwrap();
        input["apps"] = json!([]);
        assert!(validate(&input).is_err());
    }

    #[test]
    fn malformed_native_fields_never_reach_event_handler() {
        for (field, bad) in [
            ("/enabled", json!(1)),
            ("/rules/0/enabled", json!("false")),
            ("/rules/0/cursor", Value::Null),
            ("/rules/0/action/key", json!(128)),
            ("/rules/0/action/modifiers", json!(32)),
            ("/rules/0/secondary", json!(1)),
            ("/rules/0/path/1", json!([0])),
            ("/rules/0/path/1/0", json!("0")),
            ("/rules/0/trigger", json!("simulate")),
            ("/mappings/0/raw", json!(2)),
            ("/mappings/0/button", json!(8)),
            ("/tracking/linear", json!(0)),
            ("/drawing/hintDuration", json!(4)),
            ("/drawing/color", json!("#abc")),
            ("/wheel/speed", json!(10)),
            ("/wheel/apps/0/speed", json!(1)),
            ("/wheel/apps/0/smooth", Value::Null),
        ] {
            let mut input = settings();
            *input.pointer_mut(field).unwrap() = bad;
            assert!(validate(&input).is_err(), "{field}");
        }
    }
}
