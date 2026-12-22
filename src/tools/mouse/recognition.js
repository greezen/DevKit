import { buttons, toolName } from './defaults.js';
import { renderTracking } from './wheel.js';
import './recognition.css';

const rawName = raw => raw === 65534 ? 'HID 后退' : raw === 65535 ? 'HID 前进' : '按键 ' + (raw + 1);
const hex = id => '0x' + id.toString(16).padStart(4, '0').toUpperCase();
const directions = { up: '向上', down: '向下', left: '向左', right: '向右' };

function chooseBlockedButtons(host, app, ctx) {
  const dialog = document.createElement('dialog');
  dialog.innerHTML = `
    <form class="mouse-stack" method="dialog">
      <h3></h3>
      <p class="mouse-muted">选择要保留系统原始功能的按键。</p>
      <div class="mouse-block-options"></div>
      <p role="alert"></p>
      <div class="mouse-actions">
        <button type="button" class="light-button">取消</button>
        <button class="primary-button" disabled>保存</button>
      </div>
    </form>`;
  const form = dialog.querySelector('form');
  form.querySelector('h3').textContent = app.name + ' · 禁用手势';
  const submit = form.querySelector('.primary-button');
  const options = buttons.map(name => {
    const label = document.createElement('label');
    const input = document.createElement('input');
    input.type = 'checkbox';
    label.append(input, name);
    form.querySelector('.mouse-block-options').append(label);
    return input;
  });
  form.onchange = () => { submit.disabled = !options.some(box => box.checked); };
  form.querySelector('.light-button').onclick = () => dialog.close();
  form.onsubmit = async event => {
    event.preventDefault();
    submit.disabled = true;
    const blocked = [...ctx.config.blocked];
    options.forEach((box, button) => {
      if (box.checked) blocked.push({ app: app.id, name: app.name, button });
    });
    if (await ctx.save({ ...ctx.config, blocked })) dialog.close();
    else {
      form.querySelector('[role=alert]').textContent = ctx.saveError() || '未保存，请重试。';
      submit.disabled = false;
    }
  };
  dialog.onclose = () => dialog.remove();
  host.append(dialog);
  dialog.showModal();
}

function renderBlacklist(host, ctx) {
  const { config, addApp, notify, save } = ctx;
  const table = host.querySelector('table');
  const header = table.createTHead().insertRow();
  for (const name of ['应用程序', ...buttons, '']) {
    const th = document.createElement('th');
    th.textContent = name;
    header.append(th);
  }
  const apps = new Map([['', '所有应用程序']]);
  for (const { app, name } of config.blocked) {
    if (!apps.has(app)) apps.set(app, name || config.apps.find(item => item.id === app)?.name || app);
  }
  const body = table.createTBody();
  for (const [app, name] of apps) {
    const row = body.insertRow();
    const label = row.insertCell();
    label.textContent = name;
    label.title = app || name;
    buttons.forEach((buttonName, button) => {
      const input = document.createElement('input');
      input.type = 'checkbox';
      input.setAttribute('aria-label', name + ' · 禁用' + buttonName + '手势');
      const matches = entry => entry.app === app && entry.button === button;
      input.checked = config.blocked.some(matches);
      input.onchange = async () => {
        const entry = app ? { app, name, button } : { app, button };
        const blocked = input.checked ? [...config.blocked, entry] :
          config.blocked.filter(item => !matches(item));
        if (!await save({ ...config, blocked })) input.checked = !input.checked;
      };
      row.insertCell().append(input);
    });
    const actions = row.insertCell();
    if (!app) continue;
    const remove = document.createElement('button');
    remove.type = 'button';
    remove.className = 'plain-button';
    remove.textContent = '移除';
    remove.setAttribute('aria-label', '移除 ' + name + ' 的按键黑名单');
    remove.onclick = () => save({ ...config, blocked: config.blocked.filter(item => item.app !== app) });
    actions.append(remove);
  }
  host.querySelector('button').onclick = async () => {
    const app = await addApp();
    if (!app) return;
    if (apps.has(app.id)) return notify('此应用已在列表中');
    chooseBlockedButtons(host, app, ctx);
  };
}

function renderHardware(host, ctx, devices) {
  const { config, save } = ctx;
  const rows = host.querySelector('[data-devices]');
  rows.replaceChildren();
  for (const device of devices) {
    const row = document.createElement('div');
    row.className = 'mouse-hardware';
    const title = document.createElement('strong');
    title.textContent = device.name;
    title.title = device.id;
    const description = document.createElement('div');
    description.className = 'mouse-muted';
    description.textContent = [device.manufacturer, device.transport,
      '厂商 ' + hex(device.vendor), '产品 ID ' + device.product + '（' + hex(device.product) + '）'].filter(Boolean).join(' · ');
    row.append(title, description);
    rows.append(row);
  }
  if (!devices.length) rows.textContent = '暂未检测到鼠标';

  const names = new Map(devices.map(device => [device.id, device.name]));
  const lock = host.querySelector('[data-lock]');
  lock.replaceChildren(new Option('不锁定', ''));
  const ids = new Set([...names.keys(), ...config.mappings.map(item => item.device), config.lockedDevice]);
  for (const id of ids) {
    if (id) lock.add(new Option((names.get(id) || '未连接') + ' · ' + id.slice(-6), id));
  }
  lock.value = config.lockedDevice;
  lock.onchange = async () => {
    if (!await save({ ...config, lockedDevice: lock.value })) lock.value = config.lockedDevice;
  };

  const mappings = host.querySelector('[data-mappings]');
  mappings.replaceChildren();
  mappings.hidden = !config.mappings.length;
  for (const item of config.mappings) {
    const row = document.createElement('div');
    row.className = 'mouse-row';
    const title = document.createElement('span');
    title.textContent = item.device ? (names.get(item.device) || '未连接') + ' · ' + item.device.slice(-6) : '通用';
    const remove = document.createElement('button');
    remove.type = 'button';
    remove.className = 'plain-button';
    remove.textContent = '移除';
    remove.disabled = Boolean(item.device && item.device === config.lockedDevice);
    remove.onclick = () => save({ ...config, mappings: config.mappings.filter(other => other !== item) });
    row.append(title, rawName(item.raw) + ' → ' + buttons[item.button], remove);
    mappings.append(row);
  }
}

export function renderRecognition(host, ctx) {
  const { config, notify, save } = ctx;
  host.innerHTML = `
    <div class="mouse-stack mouse-recognition">
      <div class="mouse-diagnostics">
        <section class="mouse-card mouse-stack">
          <h3>按键状态检测</h3>
          <div class="mouse-signals"></div>
          <p class="mouse-muted" data-input role="status"></p>
        </section>
        <section class="mouse-card mouse-stack">
          <h3>鼠标硬件信息</h3>
          <div class="mouse-stack" data-devices></div>
        </section>
      </div>
      <section class="mouse-card mouse-stack">
        <div class="mouse-row">
          <h3>手动适配按键</h3>
          <label><input type="checkbox" data-arm>开始设置</label>
          <label>锁定适配<select data-lock></select></label>
        </div>
        <p class="mouse-muted">勾选后将光标移到目标键上，按住实际侧键约 0.5 秒。锁定可防止改写已配鼠标，不影响其使用。</p>
        <div class="mouse-targets"></div>
        <div data-mappings></div>
      </section>
      <section class="mouse-card mouse-stack mouse-blacklist">
        <div class="mouse-row"><h3>按键黑名单</h3><button type="button" class="light-button">＋ 添加应用</button></div>
        <p class="mouse-muted">勾选后保留按键原始功能，停用对应手势。全局勾选对所有应用生效。取消应用的全部勾选会移除该行。</p>
        <div class="mouse-block-table"><table aria-label="按键黑名单"></table></div>
      </section>
      <div data-tracking></div>
    </div>`;
  const find = selector => host.querySelector(selector);
  renderBlacklist(find('.mouse-blacklist'), ctx);
  renderTracking(find('[data-tracking]'), ctx);
  const arm = find('[data-arm]');
  const display = find('[data-input]');
  const signals = buttons.map(name => {
    const key = document.createElement('span');
    key.textContent = name;
    find('.mouse-signals').append(key);
    return key;
  });

  let target;
  let timer;
  let deviceSnapshot;
  let seq;
  let running;
  function cancel() {
    clearTimeout(timer);
    target?.classList.remove('is-binding');
  }
  function select(key) {
    cancel();
    target = key;
  }
  const targets = buttons.slice(3).map((name, i) => {
    const key = document.createElement('button');
    key.type = 'button';
    key.value = i + 3;
    key.className = 'light-button';
    key.textContent = name;
    key.onpointerenter = key.onfocus = () => select(key);
    key.onpointerleave = key.onblur = () => select(null);
    find('.mouse-targets').append(key);
    return key;
  });
  arm.onchange = () => {
    select(null);
    for (const key of targets) key.disabled = !arm.checked;
  };
  arm.onchange();

  function capture({ device, raw }) {
    if (device && config.lockedDevice === device) return notify('此鼠标已锁定');
    if (!device && config.lockedDevice) return notify('无法确认鼠标来源，已保护锁定的适配');
    if (!device && ctx.status().devices?.length > 1) return notify('检测到多个鼠标，请移动目标鼠标后重试');
    const button = Number(target.value);
    target.classList.add('is-binding');
    timer = setTimeout(async () => {
      cancel();
      const status = ctx.status();
      if (!host.getClientRects().length || !document.hasFocus() || !arm.checked || !status.running) return;
      const mappings = config.mappings.filter(item =>
        item.device !== device || (item.raw !== raw && item.button !== button));
      mappings.push({ device, raw, button });
      if (await save({ ...config, mappings })) notify('已适配' + buttons[button] + (device ? '' : '（通用）'));
    }, 500);
  }

  function refresh(status) {
    const devices = status.devices || [];
    const snapshot = JSON.stringify(devices);
    if (deviceSnapshot !== snapshot) {
      deviceSnapshot = snapshot;
      renderHardware(host, ctx, devices);
    }
    arm.disabled = !status.running;
    if (arm.disabled && arm.checked) {
      arm.checked = false;
      arm.onchange();
    }
    if (running === status.running && (!status.seq || seq === status.seq)) return;
    running = status.running;
    signals.forEach((node, i) => {
      node.classList.toggle('is-down', Boolean(status.running && status.pressed?.includes(i)));
      node.classList.toggle('is-last', Boolean(status.running && status.seq && !status.wheel && i === status.button));
    });
    if (!status.running) display.textContent = `请先开启${toolName}，再按键或滚动滚轮。`;
    else if (!status.seq) display.textContent = '请按键或滚动滚轮。检测时暂停 DevKit 内的鼠标手势。';
    else if (status.wheel) display.textContent = '滚轮' + directions[status.wheel];
    else {
      const key = buttons[status.button] || rawName(status.raw);
      display.textContent = key + (status.down ? '按下' : '松开') +
        (status.raw !== status.button && buttons[status.button] ? ' · ' + rawName(status.raw) : '');
    }
    if (seq === status.seq) return;
    seq = status.seq;
    cancel();
    if (arm.checked && target && !status.wheel && status.down && status.raw >= 3) capture(status);
  }
  refresh(ctx.status());
  const unsubscribe = ctx.onStatus(refresh);
  function resetSignals() {
    cancel();
    running = undefined;
    refresh({ ...ctx.status(), seq: undefined, pressed: [] });
  }
  window.addEventListener('blur', resetSignals);
  return () => {
    cancel();
    unsubscribe();
    window.removeEventListener('blur', resetSignals);
  };
}
