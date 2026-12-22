import './wheel.css';

function bindSettings(host, settings, save) {
  for (const input of host.querySelectorAll('input[name]')) {
    const property = input.name;
    const slider = input.type === 'range';
    function restore() {
      if (slider) {
        input.value = settings.speed;
        input.oninput();
      } else input.checked = settings[property];
    }
    if (slider) {
      input.oninput = () => {
        input.nextElementSibling.value = 'smooth' in settings
          ? input.value + ' 档' : input.valueAsNumber.toFixed(1) + '×';
      };
      input.disabled = !(settings.enabled ?? settings.smooth);
    }
    restore();
    input.onchange = async () => {
      const value = slider ? input.valueAsNumber : input.checked;
      if (!await save({ ...settings, [property]: value })) restore();
    };
  }
}

const wheelSpeed = '<input type="range" name="speed" min="2" max="9" step="1"><output></output>';

export function renderTracking(host, { config, save }) {
  host.innerHTML = `
    <section class="mouse-card mouse-stack mouse-tracking">
      <div class="mouse-row">
        <h3>鼠标跟踪速度</h3>
        <label><input type="checkbox" name="enabled">调节跟踪速度</label>
      </div>
      <label class="mouse-speed">跟踪速度<input type="range" name="speed" min="0.1" max="5" step="0.1"><output></output></label>
      <label><input type="checkbox" name="linear">关闭加速度</label>
      <p class="mouse-muted">仅在调节跟踪速度时生效。关闭加速度后优先使用原始位移，设备未提供时沿用系统位移。</p>
    </section>`;
  host.querySelector('[name="linear"]').disabled = !config.tracking.enabled;
  bindSettings(host, config.tracking, tracking => save({ ...config, tracking }));
}

export function renderWheel(host, { config, save, notify, addApp, appIcon }) {
  const { wheel } = config;
  host.innerHTML = `
    <div class="mouse-stack mouse-wheel">
      <div class="mouse-wheel-defaults">
        <section class="mouse-card mouse-stack">
          <h3>平滑滚轮</h3>
          <label><input type="checkbox" name="smooth">启用平滑滚轮</label>
          <label class="mouse-speed">默认滚轮速度${wheelSpeed}</label>
          <p class="mouse-muted">按住修饰键时暂停滚轮调整。触控板等连续滚动保持原样。</p>
        </section>
        <section class="mouse-card mouse-stack">
          <h3>滚轮方向</h3>
          <label><input type="checkbox" name="reverseY">反转垂直方向</label>
          <label><input type="checkbox" name="reverseX">反转水平方向</label>
          <p class="mouse-muted">相对于系统方向反转。关闭平滑后仍然生效。</p>
        </section>
      </div>
      <section class="mouse-card mouse-stack">
        <div class="mouse-row">
          <h3>按应用设置</h3>
          <button type="button" class="light-button" data-add-app>＋ 添加应用</button>
        </div>
        <p class="mouse-muted">在下列应用中单独控制平滑滚轮和速度。移除后恢复默认设置。</p>
        <div class="mouse-wheel-apps"></div>
      </section>
    </div>`;
  const saveWheel = value => save({ ...config, wheel: value });
  bindSettings(host.querySelector('.mouse-wheel-defaults'), wheel, saveWheel);
  const list = host.querySelector('.mouse-wheel-apps');
  if (!wheel.apps.length) list.textContent = '所有应用均使用默认设置';
  for (const item of wheel.apps) {
    const row = document.createElement('div');
    row.className = 'mouse-wheel-app';
    row.innerHTML = `
      <div class="mouse-row"><strong></strong></div>
      <label><input type="checkbox" name="smooth">启用平滑</label>
      <label class="mouse-speed">滚轮速度${wheelSpeed}</label>
      <button type="button" class="plain-button">移除</button>`;
    const name = item.name || config.apps.find(app => app.id === item.app)?.name || item.app;
    const icon = appIcon(item.app);
    if (icon) {
      const image = new Image(22, 22);
      image.alt = '';
      image.src = icon;
      row.querySelector('.mouse-row').prepend(image);
    }
    row.querySelector('strong').textContent = name;
    row.querySelector('strong').title = item.app;
    row.querySelector('button').setAttribute('aria-label', '移除 ' + name + ' 的滚轮设置');
    row.querySelector('button').onclick = () => saveWheel({ ...wheel, apps: wheel.apps.filter(existing => existing !== item) });
    bindSettings(row, item, updated => saveWheel({
      ...wheel, apps: wheel.apps.map(existing => existing === item ? updated : existing)
    }));
    list.append(row);
  }
  host.querySelector('[data-add-app]').onclick = async () => {
    try {
      const app = await addApp();
      if (!app) return;
      if (wheel.apps.some(item => item.app === app.id)) return notify('已添加该应用的滚轮设置');
      const override = { app: app.id, name: app.name, smooth: wheel.smooth, speed: wheel.speed };
      await saveWheel({ ...wheel, apps: [...wheel.apps, override] });
    } catch (error) {
      notify(error.message || String(error));
    }
  };
}
