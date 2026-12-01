const key = 'devkit.theme';

function readMode() {
  try {
    const saved = localStorage.getItem(key);
    if (saved === 'light' || saved === 'dark') return saved;
  } catch {
    // Web storage can be unavailable in a restricted browser.
  }
  return 'system';
}

// The main window owns the picker and native appearance. Pin windows only mirror the palette.
export function initTheme(picker) {
  const systemDark = window.matchMedia('(prefers-color-scheme: dark)');
  const meta = document.querySelector('meta[name="theme-color"]');
  let mode = readMode();
  let nativeUpdate = Promise.resolve();

  function paint() {
    const root = document.documentElement;
    root.dataset.theme = mode === 'system' ? (systemDark.matches ? 'dark' : 'light') : mode;
    if (meta) meta.content = getComputedStyle(root).getPropertyValue('--canvas').trim();
  }

  function apply() {
    paint();
    if (!picker) return;
    picker.value = mode;
    const native = window.__TAURI__?.app;
    if (native) {
      // Pass null once when returning to system mode. The OS owns native changes thereafter.
      const theme = mode === 'system' ? null : mode;
      nativeUpdate = nativeUpdate.then(() => native.setTheme(theme))
        .catch(error => console.warn('无法同步原生窗口外观', error));
    }
  }

  picker?.addEventListener('change', () => {
    mode = picker.value;
    try {
      localStorage.setItem(key, mode);
    } catch {
      // The choice still applies to this window for the current session.
    }
    apply();
  });
  systemDark.addEventListener('change', () => {
    if (mode === 'system') paint();
  });
  window.addEventListener('storage', event => {
    if (event.key !== key && event.key !== null) return;
    mode = readMode();
    apply();
  });
  apply();
}
