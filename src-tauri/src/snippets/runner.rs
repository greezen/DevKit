//! Run a saved script in a private temporary directory; never interpolate its text into argv.
use std::fs;
use std::io::{self, Read};
use std::path::Path;
use std::process::{Child, Command, ExitStatus, Stdio};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::thread;
use std::time::{Duration, Instant};

use tempfile::Builder;

#[cfg(windows)]
#[path = "windows_job.rs"]
mod tree;

#[cfg(unix)]
mod tree {
    use super::*;
    use std::os::unix::process::CommandExt;

    pub struct Group(libc::pid_t);

    impl Group {
        pub fn spawn(command: &mut Command) -> io::Result<(Child, Self)> {
            let child = command.process_group(0).spawn()?;
            let group = Self(child.id() as libc::pid_t);
            Ok((child, group))
        }
        pub fn terminate(&self) {
            // The PID of the new process is its PGID. A negative PID selects that group only.
            unsafe {
                libc::kill(-self.0, libc::SIGKILL);
            }
        }
    }
}

const TIMEOUT: Duration = Duration::from_secs(5);
const OUTPUT_LIMIT: usize = 256 * 1024;

struct Running {
    child: Child,
    group: tree::Group,
}

impl Drop for Running {
    fn drop(&mut self) {
        self.group.terminate();
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

type Candidate = (&'static str, &'static [&'static str]);

fn candidates(kind: &str) -> Result<(&'static str, &'static [Candidate]), String> {
    match kind {
        "python" => {
            #[cfg(windows)]
            return Ok((
                "snippet.py",
                &[("py", &["-3"]), ("python", &[]), ("python3", &[])],
            ));
            #[cfg(not(windows))]
            return Ok(("snippet.py", &[("python3", &[])]));
        }
        "javascript" => Ok(("snippet.cjs", &[("node", &[])])),
        "php" => Ok((
            "snippet.php",
            &[("php", &["-d", "display_errors=stderr", "-f"])],
        )),
        "shell" => {
            #[cfg(windows)]
            return Ok(("snippet.cmd", &[("cmd.exe", &["/D", "/Q", "/C"])]));
            #[cfg(not(windows))]
            return Ok(("snippet.sh", &[("/bin/sh", &[])]));
        }
        "powershell" => {
            #[cfg(windows)]
            return Ok((
                "snippet.ps1",
                &[
                    (
                        "pwsh",
                        &["-NoLogo", "-NoProfile", "-NonInteractive", "-File"],
                    ),
                    (
                        "powershell.exe",
                        &["-NoLogo", "-NoProfile", "-NonInteractive", "-File"],
                    ),
                ],
            ));
            #[cfg(not(windows))]
            return Ok((
                "snippet.ps1",
                &[(
                    "pwsh",
                    &["-NoLogo", "-NoProfile", "-NonInteractive", "-File"],
                )],
            ));
        }
        _ => Err(format!("未知脚本类型：{kind}")),
    }
}

#[cfg(unix)]
fn interpreter_path() -> std::ffi::OsString {
    let path = std::env::var_os("PATH").unwrap_or_else(|| "/usr/bin:/bin".into());
    #[cfg(target_os = "macos")]
    {
        // Finder-launched applications often receive only the system PATH.
        let extra = [Path::new("/opt/homebrew/bin"), Path::new("/usr/local/bin")];
        let dirs = std::env::split_paths(&path).chain(extra.into_iter().map(Path::to_owned));
        if let Ok(extended) = std::env::join_paths(dirs) {
            return extended;
        }
    }
    path
}

#[cfg(unix)]
fn resolve_interpreter(
    name: &str,
    search: &std::ffi::OsStr,
    cwd: &Path,
) -> Option<std::path::PathBuf> {
    use std::ffi::CString;
    use std::os::unix::ffi::OsStrExt;
    // Some emulated Linux systems return a child exiting 127 from posix_spawnp for ENOENT.
    // Resolve executables first so a genuine script exit 127 remains a script error.
    let is_executable = |p: &Path| {
        p.is_file()
            && CString::new(p.as_os_str().as_bytes())
                .is_ok_and(|s| unsafe { libc::access(s.as_ptr(), libc::X_OK) } == 0)
    };
    if name.contains('/') {
        let candidate = cwd.join(name);
        return is_executable(&candidate).then_some(candidate);
    }
    std::env::split_paths(search)
        .map(|dir| cwd.join(dir).join(name))
        .find(|candidate| is_executable(candidate))
}

fn spawn_script(dir: &Path, file: &str, choices: &[Candidate]) -> Result<Running, String> {
    #[cfg(unix)]
    let path = interpreter_path();
    for &(program, args) in choices {
        #[cfg(unix)]
        let mut command = {
            let Some(executable) = resolve_interpreter(program, &path, dir) else {
                continue;
            };
            let mut command = Command::new(executable);
            command.env("PATH", &path);
            command
        };
        #[cfg(windows)]
        let mut command = Command::new(program);
        command
            .current_dir(dir)
            .args(args)
            .arg(file)
            .env("PYTHONIOENCODING", "utf-8")
            .env("PYTHONUTF8", "1")
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        match tree::Group::spawn(&mut command) {
            Ok((child, group)) => return Ok(Running { child, group }),
            Err(e) if e.kind() == io::ErrorKind::NotFound => continue,
            Err(e) => return Err(format!("启动 {program} 失败：{e}")),
        }
    }
    let names: Vec<_> = choices.iter().map(|(program, _)| *program).collect();
    Err(format!(
        "未找到脚本解释器：{}。请安装后重新打开 DevKit。",
        names.join(" / ")
    ))
}

enum Stream {
    Out,
    Err,
}
type Output = (Stream, Result<Vec<u8>, String>);

fn read_pipe(
    stream: Stream,
    pipe: impl Read + Send + 'static,
    tx: Sender<Output>,
) -> Result<(), String> {
    thread::Builder::new()
        .name("devkit-snippet-output".into())
        .spawn(move || {
            let name = match stream {
                Stream::Out => "标准输出",
                Stream::Err => "标准错误输出",
            };
            let mut data = Vec::new();
            let result = pipe
                .take(OUTPUT_LIMIT as u64 + 1)
                .read_to_end(&mut data)
                .map_err(|e| format!("读取{name}失败：{e}"))
                .and_then(|size| {
                    if size > OUTPUT_LIMIT {
                        Err(format!("{name}超过 256 KiB，已停止脚本"))
                    } else {
                        Ok(data)
                    }
                });
            let _ = tx.send((stream, result));
        })
        .map_err(|e| format!("无法读取脚本输出：{e}"))?;
    Ok(())
}

fn collect(
    process: &mut Running,
    rx: Receiver<Output>,
    timeout: Duration,
) -> Result<(ExitStatus, Vec<u8>, Vec<u8>), String> {
    let deadline = Instant::now() + timeout;
    let mut status = None;
    let mut stdout = Vec::new();
    let mut stderr = Vec::new();
    let mut pipes_finished = 0;
    loop {
        if status.is_none() {
            status = process
                .child
                .try_wait()
                .map_err(|e| format!("等待脚本失败：{e}"))?;
            if status.is_some() {
                // Background children may otherwise hold inherited output pipes open.
                process.group.terminate();
            }
        }
        if let Some(code) = status {
            if pipes_finished == 2 {
                return Ok((code, stdout, stderr));
            }
        }
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            return Err(format!("脚本执行超时（{} 秒）", timeout.as_secs()));
        }
        let interval = remaining.min(Duration::from_millis(15));
        match rx.recv_timeout(interval) {
            Ok((stream, data)) => {
                match stream {
                    Stream::Out => stdout = data?,
                    Stream::Err => stderr = data?,
                }
                pipes_finished += 1;
            }
            Err(RecvTimeoutError::Timeout) => (),
            Err(RecvTimeoutError::Disconnected) if pipes_finished == 2 => thread::sleep(interval),
            Err(RecvTimeoutError::Disconnected) => return Err("脚本输出读取线程意外结束".into()),
        }
    }
}

pub(super) fn run(kind: &str, body: &str) -> Result<String, String> {
    run_with_timeout(kind, body, TIMEOUT)
}

fn has_php_open_tag(body: &str) -> bool {
    body.match_indices("<?").any(|(index, _)| {
        let after = &body.as_bytes()[index + 2..];
        after.starts_with(b"=")
            || (after
                .get(..3)
                .is_some_and(|s| s.eq_ignore_ascii_case(b"php"))
                && matches!(after.get(3), None | Some(b' ' | b'\t' | b'\r' | b'\n')))
    })
}

pub(super) fn run_with_timeout(
    kind: &str,
    body: &str,
    timeout: Duration,
) -> Result<String, String> {
    let (file, interpreters) = candidates(kind)?;
    // PHP treats a file without an opening tag as literal output.
    if kind == "php" && !has_php_open_tag(body) {
        return Err(
            "PHP 脚本缺少开始标签，请使用 <?php 后接换行或空格，或使用 <?= 输出表达式。".into(),
        );
    }
    let mut builder = Builder::new();
    builder.prefix("devkit-snippet-");
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        builder.permissions(fs::Permissions::from_mode(0o700));
    }
    let folder = builder
        .tempdir()
        .map_err(|e| format!("无法创建脚本临时目录：{e}"))?;
    let dir = folder.path();
    let mut script = body.to_owned();
    let mut entry = file;
    if kind == "powershell" {
        // UTF-8 BOM also lets Windows PowerShell 5.1 read non-ASCII source.
        script.insert(0, '\u{feff}');
        // Windows PowerShell 5.1 can have redirected pipes without a console code page.
        // Configure the pipe writers directly, including on that .NET Framework host.
        let launch = r#"$OutputEncoding = [Text.UTF8Encoding]::new($false)
$outWriter = [IO.StreamWriter]::new([Console]::OpenStandardOutput(), $OutputEncoding)
$errWriter = [IO.StreamWriter]::new([Console]::OpenStandardError(), $OutputEncoding)
$outWriter.AutoFlush = $true
$errWriter.AutoFlush = $true
[Console]::SetOut($outWriter)
[Console]::SetError($errWriter)
& ./snippet.ps1
if (-not $?) {
    if ($LASTEXITCODE) { exit $LASTEXITCODE }
    exit 1
}
"#;
        fs::write(dir.join("launch.ps1"), launch).map_err(|e| format!("无法写入启动脚本：{e}"))?;
        entry = "launch.ps1";
    }
    #[cfg(windows)]
    if kind == "shell" {
        script = format!(
            "@echo off\r\n@chcp 65001 >nul 2>nul\r\n{}",
            body.replace("\r\n", "\n").replace('\n', "\r\n")
        );
    }
    fs::write(dir.join(file), script).map_err(|e| format!("无法写入临时脚本：{e}"))?;
    let mut process = spawn_script(dir, entry, interpreters)?;
    let (tx, rx) = mpsc::channel();
    read_pipe(
        Stream::Out,
        process.child.stdout.take().expect("stdout piped"),
        tx.clone(),
    )?;
    read_pipe(
        Stream::Err,
        process.child.stderr.take().expect("stderr piped"),
        tx,
    )?;
    let (status, stdout, stderr) = collect(&mut process, rx, timeout)?;
    if !status.success() {
        let detail: String = String::from_utf8_lossy(&stderr)
            .trim()
            .chars()
            .take(1200)
            .collect();
        return Err(if detail.is_empty() {
            format!("脚本执行失败（{status}）")
        } else {
            format!("脚本执行失败（{status}）：{detail}")
        });
    }
    String::from_utf8(stdout).map_err(|_| "脚本标准输出不是有效的 UTF-8，请检查脚本输出编码".into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(unix)]
    #[test]
    fn searches_path_in_order_and_skips_unusable_candidates() {
        use std::os::unix::fs::PermissionsExt;
        let temp = tempfile::tempdir().unwrap();
        let shadow = temp.path().join("shadow");
        let nvm = temp.path().join("nvm custom/bin");
        fs::create_dir_all(&shadow).unwrap();
        fs::create_dir_all(&nvm).unwrap();
        fs::write(shadow.join("node"), "not executable").unwrap();
        fs::set_permissions(shadow.join("node"), fs::Permissions::from_mode(0o600)).unwrap();
        let node = nvm.join("node");
        fs::write(&node, "#!/bin/sh\nexit 127\n").unwrap();
        fs::set_permissions(&node, fs::Permissions::from_mode(0o700)).unwrap();
        let path = std::env::join_paths([shadow, nvm]).unwrap();
        assert_eq!(resolve_interpreter("node", &path, temp.path()), Some(node));
        assert_eq!(resolve_interpreter("absent", &path, temp.path()), None);
        assert!(run("shell", "exit 127")
            .unwrap_err()
            .contains("脚本执行失败"));
    }

    #[test]
    fn reports_missing_interpreter() {
        let dir = tempfile::tempdir().unwrap();
        let err = spawn_script(
            dir.path(),
            "snippet.py",
            &[("devkit-nonexistent-interpreter-73ac70", &[])],
        )
        .err()
        .unwrap();
        assert!(err.contains("未找到脚本解释器"));
    }
}
