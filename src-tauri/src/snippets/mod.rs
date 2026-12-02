//! Local snippets and their Tauri commands. The lock file is stable across atomic replacements.
mod runner;
pub(crate) mod trigger;

use std::collections::HashSet;
use std::fs::{self, File};
use std::io::{self, BufReader};
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use tauri::{AppHandle, Emitter, Manager};
use tempfile::NamedTempFile;

const MAX_BODY_BYTES: usize = 256 * 1024;
pub const CHANGED_EVENT: &str = "devkit://snippets-changed";

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
pub struct StoredSnippet {
    pub id: String,
    pub name: String,
    pub trigger: String,
    pub kind: String,
    pub body: String,
    pub enabled: bool,
}

fn validate(entries: &[StoredSnippet]) -> Result<(), String> {
    let mut ids = HashSet::new();
    let mut triggers = HashSet::new();
    let mut enabled = Vec::new();
    for entry in entries {
        let identifier_char = |c: u8| c.is_ascii_alphanumeric() || matches!(c, b'-' | b'_');
        if entry.id.is_empty() || entry.id.len() > 64 || !entry.id.bytes().all(identifier_char) {
            return Err("短语 ID 必须是 1 到 64 位字母、数字、下划线或连字符".into());
        }
        if !ids.insert(&entry.id) {
            return Err(format!("短语 ID 重复：{}", entry.id));
        }
        if entry.name.trim().is_empty() {
            return Err("请输入短语名称".into());
        }
        if !entry.trigger.strip_prefix(':').is_some_and(|suffix| {
            (1..=32).contains(&suffix.len()) && suffix.bytes().all(identifier_char)
        }) {
            return Err("触发词需以 : 开头，后接 1 到 32 位英文字母、数字、下划线或连字符".into());
        }
        if !triggers.insert(&entry.trigger) {
            return Err(format!("触发词已被使用：{}", entry.trigger));
        }
        if entry.enabled {
            enabled.push(entry.trigger.as_str());
        }
        if !matches!(
            entry.kind.as_str(),
            "text" | "python" | "javascript" | "php" | "shell" | "powershell"
        ) {
            return Err(format!("未知的短语类型：{}", entry.kind));
        }
        if entry.body.len() > MAX_BODY_BYTES {
            return Err("单条短语内容不能超过 256 KiB".into());
        }
    }
    enabled.sort_unstable();
    for pair in enabled.windows(2) {
        if pair[1].starts_with(pair[0]) {
            return Err(format!(
                "已启用的触发词 {} 和 {} 存在前缀冲突",
                pair[0], pair[1]
            ));
        }
    }
    Ok(())
}

fn config_dir(app: &AppHandle) -> Result<PathBuf, String> {
    app.path().app_config_dir().map_err(|e| e.to_string())
}

fn read_from(dir: &Path) -> Result<Vec<StoredSnippet>, String> {
    let file = match File::open(dir.join("snippets.json")) {
        Ok(file) => file,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(e) => return Err(format!("无法打开短语文件：{e}")),
    };
    let mut entries: Vec<StoredSnippet> = serde_json::from_reader(BufReader::new(file))
        .map_err(|e| format!("无法读取短语 JSON：{e}"))?;
    for entry in &mut entries {
        trigger::normalize(&mut entry.trigger);
    }
    validate(&entries)?;
    Ok(entries)
}

/// Readers see a complete old or new file. An atomic rename is the commit point.
pub fn read_all(app: &AppHandle) -> Result<Vec<StoredSnippet>, String> {
    read_from(&config_dir(app)?)
}

fn update<T>(
    dir: &Path,
    edit: impl FnOnce(&mut Vec<StoredSnippet>) -> Result<T, String>,
) -> Result<T, String> {
    fs::create_dir_all(dir).map_err(|e| format!("无法创建短语目录：{e}"))?;
    let lock = File::options()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(dir.join("snippets.lock"))
        .map_err(|e| format!("无法打开短语写锁：{e}"))?;
    lock.lock().map_err(|e| format!("无法锁定短语文件：{e}"))?;
    let mut entries = read_from(dir)?;
    let result = edit(&mut entries)?;
    validate(&entries)?;
    let mut temp = NamedTempFile::new_in(dir).map_err(|e| format!("无法写入短语临时文件：{e}"))?;
    serde_json::to_writer_pretty(temp.as_file_mut(), &entries)
        .map_err(|e| format!("无法保存短语 JSON：{e}"))?;
    temp.as_file()
        .sync_all()
        .map_err(|e| format!("写入短语失败：{e}"))?;
    temp.persist(dir.join("snippets.json"))
        .map_err(|e| format!("替换短语文件失败：{e}"))?;
    // The replacement is already committed. Directory fsync additionally protects it on power loss.
    #[cfg(unix)]
    if let Ok(directory) = File::open(dir) {
        let _ = directory.sync_all();
    }
    Ok(result)
}

fn save_to(dir: &Path, mut snippet: StoredSnippet) -> Result<StoredSnippet, String> {
    trigger::normalize(&mut snippet.trigger);
    if snippet.id.is_empty() {
        snippet.id = uuid::Uuid::new_v4().to_string();
    }
    update(dir, |entries| {
        if let Some(old) = entries.iter_mut().find(|s| s.id == snippet.id) {
            *old = snippet.clone();
        } else {
            entries.push(snippet.clone());
        }
        Ok(snippet)
    })
}

fn remove_from(dir: &Path, id: &str) -> Result<(), String> {
    update(dir, |entries| {
        let index = entries
            .iter()
            .position(|s| s.id == id)
            .ok_or("短语不存在")?;
        entries.remove(index);
        Ok(())
    })
}

async fn off_thread<T: Send + 'static>(
    work: impl FnOnce() -> Result<T, String> + Send + 'static,
) -> Result<T, String> {
    tauri::async_runtime::spawn_blocking(work)
        .await
        .map_err(|e| format!("短语后台任务失败：{e}"))?
}

#[tauri::command]
pub async fn list_snippets(app: AppHandle) -> Result<Vec<StoredSnippet>, String> {
    off_thread(move || read_all(&app)).await
}

#[tauri::command]
pub async fn save_snippet(app: AppHandle, snippet: StoredSnippet) -> Result<StoredSnippet, String> {
    let dir = config_dir(&app)?;
    let saved = off_thread(move || save_to(&dir, snippet)).await?;
    let _ = app.emit(CHANGED_EVENT, ());
    Ok(saved)
}

#[tauri::command]
pub async fn delete_snippet(app: AppHandle, id: String) -> Result<(), String> {
    let dir = config_dir(&app)?;
    off_thread(move || remove_from(&dir, &id)).await?;
    let _ = app.emit(CHANGED_EVENT, ());
    Ok(())
}

fn render_from(
    dir: &Path,
    id: &str,
    expected_trigger: Option<&str>,
    valid: impl FnOnce() -> bool,
) -> Result<String, String> {
    let snippet = read_from(dir)?
        .into_iter()
        .find(|s| s.id == id)
        .ok_or("短语不存在")?;
    if !snippet.enabled {
        return Err("该短语已停用".into());
    }
    if expected_trigger.is_some_and(|trigger| trigger != snippet.trigger) || !valid() {
        return Err("该缩写已变更或输入目标已失效".into());
    }
    if snippet.kind == "text" {
        return Ok(snippet.body);
    }
    runner::run(&snippet.kind, &snippet.body)
}

/// Resolve by ID at execution time so a cached trigger cannot run a disabled or deleted entry.
pub async fn render(app: &AppHandle, id: &str) -> Result<String, String> {
    let dir = config_dir(app)?;
    let id = id.to_owned();
    off_thread(move || render_from(&dir, &id, None, || true)).await
}

/// A keyboard match and the saved script must still refer to the same trigger at execution time.
pub async fn render_match(
    app: &AppHandle,
    id: &str,
    trigger: &str,
    valid: impl Fn() -> bool + Send + 'static,
) -> Result<String, String> {
    let dir = config_dir(app)?;
    let id = id.to_owned();
    let trigger = trigger.to_owned();
    off_thread(move || render_from(&dir, &id, Some(&trigger), valid)).await
}

#[tauri::command]
pub async fn render_snippet(app: AppHandle, id: String) -> Result<String, String> {
    render(&app, &id).await
}

#[cfg(test)]
mod tests;
