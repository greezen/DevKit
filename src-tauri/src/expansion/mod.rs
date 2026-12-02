mod matcher;
#[cfg(target_os = "linux")]
#[path = "linux.rs"]
mod platform;
#[cfg(target_os = "macos")]
#[path = "macos.rs"]
mod platform;
#[cfg(target_os = "windows")]
#[path = "windows.rs"]
mod platform;

use matcher::{Matcher, Rule};
use serde::Serialize;
use std::{
    fs::{self, File, TryLockError},
    io::ErrorKind,
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, AtomicU64, Ordering::SeqCst},
        Arc, Mutex,
    },
    time::Duration,
};
use tauri::{AppHandle, Emitter, Listener, Manager, State};

#[derive(Clone, Copy)]
enum Key {
    Ascii(u8),
    Backspace,
}

struct Engine {
    app: AppHandle,
    matcher: Mutex<Matcher<platform::Target>>,
    revision: AtomicU64,
    live: AtomicBool,
    queue: Mutex<Queue>,
    insertion: Mutex<()>,
    last_error: Mutex<String>,
}

struct Match {
    target: platform::Target,
    rule: Rule,
    revision: u64,
}

#[derive(Default)]
struct Queue {
    running: bool,
    next: Option<Match>,
}

impl Engine {
    fn new(app: AppHandle, rules: Vec<Rule>) -> Self {
        Self {
            app,
            matcher: Mutex::new(Matcher::new(rules)),
            revision: AtomicU64::new(0),
            live: AtomicBool::new(true),
            queue: Mutex::default(),
            insertion: Mutex::default(),
            last_error: Mutex::default(),
        }
    }

    fn tracking(&self) -> bool {
        self.matcher.lock().is_ok_and(|matcher| matcher.tracking())
    }

    fn interrupt(&self) {
        self.revision.fetch_add(1, SeqCst);
        if let Ok(mut matcher) = self.matcher.lock() {
            matcher.reset();
        }
    }

    fn key(self: &Arc<Self>, target: platform::Target, key: Key) {
        let revision = self.revision.fetch_add(1, SeqCst) + 1;
        if !self.live.load(SeqCst) {
            return;
        }
        let Some(rule) = self
            .matcher
            .lock()
            .ok()
            .and_then(|mut matcher| matcher.advance(target.clone(), key))
        else {
            return;
        };
        let job = Match {
            target,
            rule,
            revision,
        };
        let Ok(mut queue) = self.queue.lock() else {
            return;
        };
        if queue.running {
            // A slow script may be finishing. Keep only the latest fully matched trigger.
            queue.next = Some(job);
            return;
        }
        queue.running = true;
        drop(queue);
        let engine = self.clone();
        tauri::async_runtime::spawn(async move {
            let mut next = Some(job);
            while let Some(job) = next {
                engine.expand(job).await;
                let Ok(mut queue) = engine.queue.lock() else {
                    return;
                };
                next = queue.next.take();
                queue.running = next.is_some();
            }
        });
    }

    fn valid(&self, revision: u64) -> bool {
        self.live.load(SeqCst) && self.revision.load(SeqCst) == revision
    }

    async fn expand(self: &Arc<Self>, job: Match) {
        // Leave OS focus/permission calls and the native edit off the async runtime's worker threads.
        let engine = self.clone();
        let checked = tauri::async_runtime::spawn_blocking(move || {
            // The observing hook returns before the original application's final key event.
            std::thread::sleep(Duration::from_millis(35));
            let valid = || engine.valid(job.revision);
            if !valid() {
                return None;
            }
            #[cfg(target_os = "macos")]
            let current = platform::is_current(&job.target, &job.rule.trigger, &valid);
            #[cfg(not(target_os = "macos"))]
            let current = platform::is_current(&job.target, &job.rule.trigger);
            (current && valid()).then_some(job)
        })
        .await;
        let Ok(Some(job)) = checked else {
            return;
        };
        let guard = self.clone();
        let revision = job.revision;
        let result =
            crate::snippets::render_match(&self.app, &job.rule.id, &job.rule.trigger, move || {
                guard.valid(revision)
            })
            .await;
        if !self.valid(job.revision) {
            return;
        }
        let engine = self.clone();
        let _ = tauri::async_runtime::spawn_blocking(move || {
            let Ok(_guard) = engine.insertion.lock() else {
                return;
            };
            let valid = || engine.valid(job.revision);
            if !valid() {
                return;
            }
            let result = result.and_then(|text| {
                platform::replace(&engine.app, &job.target, &job.rule.trigger, &text, &valid)
            });
            if let Err(err) = result {
                engine.report(err);
            }
        })
        .await;
    }

    fn update(&self) -> Result<(), String> {
        self.interrupt();
        let rules = read_rules(&self.app);
        let mut matcher = self.matcher.lock().map_err(|_| "展开规则状态异常")?;
        self.revision.fetch_add(1, SeqCst);
        match rules {
            Ok(rules) => {
                *matcher = Matcher::new(rules);
                Ok(())
            }
            Err(err) => {
                *matcher = Matcher::new(Vec::new());
                Err(err)
            }
        }
    }

    #[cfg(any(target_os = "windows", target_os = "linux"))]
    fn failed(&self, message: String) {
        self.live.store(false, SeqCst);
        self.interrupt();
        self.report(message);
    }

    fn report(&self, message: String) {
        if let Ok(mut error) = self.last_error.lock() {
            *error = message;
        }
        let _ = self.app.emit("devkit://expansion-status-changed", ());
    }
}

fn read_rules(app: &AppHandle) -> Result<Vec<Rule>, String> {
    Ok(crate::snippets::read_all(app)?
        .into_iter()
        .filter(|rule| rule.enabled)
        .map(|rule| Rule {
            id: rule.id,
            trigger: rule.trigger,
        })
        .collect())
}

// A stable lock file guards both the hook and the persistent flag. Never unlink the lock file:
// unlinking would let another process lock a new inode while the old owner is still running.
struct ServiceLease {
    lock: File,
    flag: PathBuf,
}

impl ServiceLease {
    fn claim(dir: &Path) -> Result<Self, String> {
        fs::create_dir_all(dir).map_err(|err| err.to_string())?;
        let lock = File::options()
            .create(true)
            .truncate(false)
            .read(true)
            .write(true)
            .open(dir.join("expansion.lock"))
            .map_err(|err| err.to_string())?;
        lock.try_lock().map_err(|err| match err {
            TryLockError::WouldBlock => {
                "全局展开已由另一个 DevKit 实例管理，请在该实例中操作。".into()
            }
            TryLockError::Error(err) => format!("无法锁定全局展开服务：{err}"),
        })?;
        Ok(Self {
            lock,
            flag: dir.join(ENABLED_FLAG),
        })
    }

    fn persist(&self, enabled: bool) -> Result<(), String> {
        if enabled {
            fs::write(&self.flag, b"1").map_err(|err| err.to_string())
        } else {
            match fs::remove_file(&self.flag) {
                Err(err) if err.kind() != ErrorKind::NotFound => Err(err.to_string()),
                _ => Ok(()),
            }
        }
    }
}

impl Drop for ServiceLease {
    fn drop(&mut self) {
        // A concurrently starting script may still hold the inherited open file description.
        // Release ownership when the service stops even if that descriptor has not closed yet.
        let _ = self.lock.unlock();
    }
}

const ENABLED_FLAG: &str = "expansion-enabled";

#[derive(Default)]
struct Service {
    enabled: bool,
    message: String,
    engine: Option<Arc<Engine>>,
    watch: Option<platform::Watch>,
    lease: Option<ServiceLease>,
}

impl Service {
    fn stop(&mut self) {
        if let Some(engine) = self.engine.take() {
            engine.live.store(false, SeqCst);
            engine.interrupt();
            // Set invalid first, then drain only an in-flight native edit (never wait for a script).
            drop(engine.insertion.lock());
        }
        self.watch.take();
    }

    fn start(&mut self, app: &AppHandle, prompt: bool) -> Result<(), String> {
        if self
            .engine
            .as_ref()
            .is_some_and(|engine| engine.live.load(SeqCst))
        {
            return Ok(());
        }
        self.stop();
        platform::supported()?;
        let engine = Arc::new(Engine::new(app.clone(), read_rules(app)?));
        let watch = platform::start(engine.clone(), prompt)?;
        self.engine = Some(engine);
        self.watch = Some(watch);
        Ok(())
    }

    fn acquire(&mut self, dir: &Path) -> Result<ServiceLease, String> {
        match self.lease.take() {
            Some(lease) => Ok(lease),
            None => ServiceLease::claim(dir),
        }
    }

    fn enable(&mut self, app: &AppHandle, lease: ServiceLease, prompt: bool) -> Result<(), String> {
        self.start(app, prompt)?;
        if prompt {
            if let Err(err) = lease.persist(true) {
                self.stop();
                return Err(err);
            }
        }
        self.lease = Some(lease);
        self.enabled = true;
        Ok(())
    }

    fn disable(&mut self, dir: &Path) -> Result<(), String> {
        // A second instance must acquire the same lock before it can change the owner's preference.
        let lease = self.acquire(dir)?;
        self.stop();
        lease.persist(false)?;
        self.enabled = false;
        Ok(())
    }

    fn status(&self) -> Status {
        let support = platform::supported();
        let mut message = self
            .engine
            .as_ref()
            .and_then(|engine| engine.last_error.lock().ok().map(|message| message.clone()))
            .unwrap_or_default();
        if message.is_empty() {
            message = self.message.clone();
        }
        if let Err(reason) = &support {
            message = reason.clone();
        }
        Status {
            enabled: self.enabled,
            active: self
                .engine
                .as_ref()
                .is_some_and(|engine| engine.live.load(SeqCst)),
            message,
            supported: support.is_ok(),
            platform: std::env::consts::OS,
        }
    }
}

impl Drop for Service {
    fn drop(&mut self) {
        // Invalidate outstanding renders and detach the listener before the lease is dropped.
        self.stop();
    }
}

#[derive(Default)]
pub struct Expansion(Mutex<Service>);

#[derive(Serialize)]
pub struct Status {
    enabled: bool,
    active: bool,
    message: String,
    supported: bool,
    platform: &'static str,
}

pub fn setup(app: &AppHandle) {
    let handle = app.clone();
    app.listen(crate::snippets::CHANGED_EVENT, move |_| {
        let state = handle.state::<Expansion>();
        if let Ok(service) = state.0.lock() {
            if let Some(engine) = &service.engine {
                if let Err(err) = engine.update() {
                    engine.report(err);
                }
            }
        };
    });
    let Ok(dir) = app.path().app_config_dir() else {
        return;
    };
    if !dir.join(ENABLED_FLAG).is_file() {
        return;
    }
    let state = app.state::<Expansion>();
    if let Ok(mut service) = state.0.lock() {
        match service.acquire(&dir) {
            // The previous owner may have disabled expansion between the initial read and the lock.
            Ok(lease) if lease.flag.is_file() => {
                service.enabled = true;
                if let Err(err) = service.enable(app, lease, false) {
                    service.message = err;
                }
            }
            Ok(_) => {}
            Err(err) => service.message = err,
        }
    };
}

#[tauri::command]
pub fn expansion_status(state: State<'_, Expansion>) -> Result<Status, String> {
    Ok(state.0.lock().map_err(|_| "展开服务状态异常")?.status())
}

fn set_enabled(app: &AppHandle, enabled: bool) -> Result<Status, String> {
    let state = app.state::<Expansion>();
    let mut service = state.0.lock().map_err(|_| "展开服务状态异常")?;
    service.message.clear();
    let dir = app.path().app_config_dir().map_err(|err| err.to_string())?;
    if enabled {
        if let Err(err) = service
            .acquire(&dir)
            .and_then(|lease| service.enable(app, lease, true))
        {
            service.message = err;
        }
    } else {
        service.disable(&dir)?;
    }
    Ok(service.status())
}

#[tauri::command]
pub async fn set_expansion_enabled(app: AppHandle, enabled: bool) -> Result<Status, String> {
    #[cfg(target_os = "macos")]
    {
        // AppKit owns the monitor on its main thread. Acquire the service lock there as well.
        let (reply, mut result) = tauri::async_runtime::channel(1);
        let handle = app.clone();
        app.run_on_main_thread(move || {
            let _ = reply.try_send(set_enabled(&handle, enabled));
        })
        .map_err(|err| err.to_string())?;
        result.recv().await.ok_or("应用已退出")?
    }
    #[cfg(not(target_os = "macos"))]
    set_enabled(&app, enabled)
}

#[cfg(target_os = "macos")]
pub fn shutdown(app: &AppHandle) {
    let state = app.state::<Expansion>();
    let mut service = state.0.lock().unwrap_or_else(|err| err.into_inner());
    service.stop();
}

#[cfg(test)]
mod ownership_tests {
    use super::*;

    #[test]
    fn another_process_cannot_take_hook_or_clear_flag() {
        const CHILD_DIR: &str = "DEVKIT_TEST_EXPANSION_LEASE_DIR";
        if let Some(dir) = std::env::var_os(CHILD_DIR) {
            let dir = Path::new(&dir);
            assert!(ServiceLease::claim(dir).is_err());
            assert!(Service::default().disable(dir).is_err());
            assert!(dir.join(ENABLED_FLAG).is_file());
            return;
        }
        let dir = tempfile::tempdir().unwrap();
        let owner = ServiceLease::claim(dir.path()).unwrap();
        owner.persist(true).unwrap();
        let status = std::process::Command::new(std::env::current_exe().unwrap())
            .args([
                "--exact",
                "expansion::ownership_tests::another_process_cannot_take_hook_or_clear_flag",
            ])
            .env(CHILD_DIR, dir.path())
            .status()
            .unwrap();
        assert!(status.success());
        assert!(owner.flag.is_file());
        // Hold a duplicate as a forked child can do between fork and exec on Unix.
        let inherited = owner.lock.try_clone().unwrap();
        drop(owner);
        let mut successor = Service::default();
        successor.disable(dir.path()).unwrap();
        assert!(!dir.path().join(ENABLED_FLAG).exists());
        assert!(ServiceLease::claim(dir.path()).is_ok());
        drop(inherited);
    }
}
