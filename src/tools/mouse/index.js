import './style.css';
import { defaults, toolName } from './defaults.js';
import { renderRules } from './rules.js';
import { renderRecognition } from './recognition.js';
import { renderWheel } from './wheel.js';

const invoke = window.__TAURI__?.core?.invoke;
const previewKey = 'devkit.mouse';
const tabs = { recognition: renderRecognition, rules: renderRules, wheel: renderWheel };

function manualApp(host) {
  return new Promise(resolve => {
    const dialog = document.createElement('dialog');
    dialog.innerHTML = `
      <form method="dialog" class="mouse-stack">
        <h3>添加应用程序</h3>
        <label>应用名称<input name="app" required placeholder="Safari 浏览器" maxlength="128"></label>
        <label>Bundle ID<input name="bundle" required placeholder="com.apple.Safari" maxlength="256" pattern="[a-zA-Z0-9.\\-]+"></label>
        <div class="mouse-actions">
          <button class="light-button" formnovalidate>取消</button>
          <button class="primary-button" value="ok">添加</button>
        </div>
      </form>`;
    host.append(dialog);
    dialog.onclose = () => {
      const fields = dialog.querySelector('form').elements;
      const name = fields.app.value.trim();
      resolve(dialog.returnValue === 'ok' && name ? { name, id: fields.bundle.value } : null);
      dialog.remove();
    };
    dialog.showModal();
  });
}

function mount(container, { icon, notify }) {
  container.innerHTML = `
    <div class="mouse-module mouse-stack">
      <header class="mouse-engine mouse-card mouse-row">
        <div>
          <h2>${toolName} <span></span></h2>
          <p class="mouse-muted" role="status"></p>
        </div>
        <button class="light-button" data-retry hidden>重试启动</button>
        <button class="primary-button" data-power disabled>开启${toolName}</button>
      </header>
      <div class="mouse-tabs" role="group" aria-label="${toolName}设置">
        <button data-tab="recognition">按键识别</button>
        <button data-tab="rules">手势设置</button>
        <button data-tab="wheel">平滑滚轮</button>
      </div>
      <div class="mouse-body"></div>
    </div>`;
  const find = selector => container.querySelector(selector);
  const power = find('[data-power]');
  const retry = find('[data-retry]');
  const host = find('.mouse-body');
  const details = find('[role=status]');
  const badge = find('.mouse-engine span');
  let active = 'rules';
  let config;
  let storedConfig;
  let status = { running: false, supported: false, devices: [] };
  let alive = true;
  let busy = false;
  let revision = 0;
  let cleanup;
  let timer;
  let saveError = '';
  const icons = new Map();
  const listeners = new Set();
  const selection = {};

  function updateEngine() {
    power.disabled = busy || !config || !status.supported;
    power.hidden = !status.supported;
    power.textContent = (config?.enabled ? '关闭' : '开启') + toolName;
    power.className = config?.enabled ? 'light-button' : 'primary-button';
    retry.hidden = !config?.enabled || status.running || !status.supported;
    retry.disabled = busy;
    const state = !status.supported ? '预览' : status.running ? '运行中' : config?.enabled ? '未启动' : '已关闭';
    const message = !status.supported ? '仅 macOS 桌面版可接管鼠标。此处可保存和预览规则。'
      : status.message || (status.running ? '设置自动保存，隐藏窗口后继续运行。'
        : '开启需要输入监控和辅助功能权限。请避免与其他鼠标手势软件同时接管。');
    if (badge.textContent !== state) badge.textContent = state;
    badge.classList.toggle('is-on', status.running);
    details.classList.toggle('is-error', Boolean(status.error));
    if (details.textContent !== message) details.textContent = message;
  }

  function receive({ events = [], ...info }) {
    status = info;
    updateEngine();
    for (const event of events.length ? events : [null]) {
      status = { ...info, ...event };
      listeners.forEach(refresh => refresh(status));
    }
  }

  async function refresh() {
    clearTimeout(timer);
    if (!alive || !invoke || !config || !container.isConnected || document.hidden) return;
    const token = ++revision;
    const diagnose = active === 'recognition';
    try {
      const next = await invoke('mouse_status', { diagnose });
      if (token === revision && alive) receive(next);
    } catch (error) {
      if (token === revision && alive) receive({ ...status, error: true, message: String(error) });
    }
    if (alive && token === revision && status.supported) {
      timer = setTimeout(refresh, diagnose && document.hasFocus() && status.running ? 65 : 1800);
    }
  }

  async function cacheIcons(ids) {
    if (!status.supported) return;
    const missing = [...new Set(ids)].filter(id => id && !icons.has(id)).slice(0, 64);
    if (!missing.length) return;
    try {
      const data = await invoke('mouse_app_icons', { ids: missing });
      for (const [id, url] of Object.entries(data)) icons.set(id, url);
    } catch { /* The application name remains visible if the icon isn't available. */ }
  }

  async function addApp() {
    if (!status.supported) return manualApp(host);
    try {
      const app = await invoke('mouse_pick_app');
      if (app.error) notify(app.error);
      if (!app.id) return null;
      await cacheIcons([app.id]);
      return app;
    } catch (error) {
      notify(String(error));
      return null;
    }
  }

  async function exportRules(rules, drag = false) {
    if (status.supported) {
      if (!storedConfig) {
        await invoke('mouse_save', { config, prompt: false });
        storedConfig = true;
      }
      const result = await invoke('mouse_export', { ids: rules.map(rule => rule.id), drag });
      if (result.error) throw new Error(result.error);
      return;
    }
    const data = JSON.stringify({ format: 'devkit.mouse.v1', rules });
    const link = document.createElement('a');
    link.download = `DevKit-${toolName}.json`;
    link.href = URL.createObjectURL(new Blob([data], { type: 'application/json' }));
    link.click();
    setTimeout(() => URL.revokeObjectURL(link.href), 1000);
  }

  function render() {
    cleanup?.();
    for (const button of container.querySelectorAll('[data-tab]')) {
      button.setAttribute('aria-pressed', String(active === button.dataset.tab));
    }
    cleanup = tabs[active](host, {
      config, selection, save, addApp, icon, notify, native: status.supported,
      exportRules, dragRules: rules => exportRules(rules, true),
      appIcon: id => icons.get(id), saveError: () => saveError, status: () => status,
      onStatus(callback) {
        listeners.add(callback);
        return () => listeners.delete(callback);
      }
    });
  }

  async function save(next, prompt = false) {
    if (busy || !alive) return false;
    busy = true;
    saveError = '';
    revision++;
    updateEngine();
    try {
      if (invoke) {
        const state = await invoke('mouse_save', { config: next, prompt });
        if (!alive) return false;
        storedConfig = true;
        receive(state);
      } else localStorage.setItem(previewKey, JSON.stringify(next));
      config = next;
      render();
      return true;
    } catch (error) {
      saveError = error.message || String(error);
      notify(saveError);
      return false;
    } finally {
      busy = false;
      updateEngine();
      refresh();
    }
  }

  power.onclick = () => save({ ...config, enabled: !config.enabled }, !config.enabled);
  retry.onclick = () => save(config, true);
  for (const button of container.querySelectorAll('[data-tab]')) {
    button.onclick = () => {
      if (!config || busy || active === button.dataset.tab) return;
      active = button.dataset.tab;
      render();
      refresh();
    };
  }

  async function load() {
    try {
      const stored = invoke ? await invoke('mouse_load') : JSON.parse(localStorage.getItem(previewKey) || 'null');
      if (!alive) return;
      storedConfig = Boolean(stored);
      config = stored || defaults();
      if (invoke) await refresh();
      else updateEngine();
      await cacheIcons([...config.apps.map(app => app.id), ...config.wheel.apps.map(item => item.app)]);
      if (alive) render();
    } catch (error) {
      config = null;
      power.disabled = true;
      details.classList.add('is-error');
      details.textContent = '读取失败，未覆盖设置。' + String(error);
    }
  }
  const triggers = ['hashchange', 'focus', 'blur', 'pageshow'];
  for (const name of triggers) window.addEventListener(name, refresh);
  document.addEventListener('visibilitychange', refresh);
  load();
  return () => {
    alive = false;
    clearTimeout(timer);
    cleanup?.();
    for (const name of triggers) window.removeEventListener(name, refresh);
    document.removeEventListener('visibilitychange', refresh);
  };
}

export default {
  id: 'mouse', title: toolName, subtitle: '识别按键，按应用设置鼠标手势与平滑滚轮。',
  icon: 'mouse', order: 100, group: '效率工具', mount,
  async deactivate() {
    if (!invoke) return;
    const config = await invoke('mouse_load');
    if (config?.enabled) await invoke('mouse_save', { config: { ...config, enabled: false }, prompt: false });
  }
};
