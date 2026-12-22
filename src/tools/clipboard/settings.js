import './settings.css';

const commands = { open: '打开剪贴板历史', next: '顺序粘贴', reset: '重置粘贴顺序' };
const keys = { cmd: '⌘', ctrl: '⌃', opt: '⌥', shift: '⇧', space: '空格' };

function shortcut(event) {
  if (event.key === 'Backspace' || event.key === 'Delete') return '';
  if (!event.metaKey && !event.ctrlKey && !event.altKey) return null;
  if (!/^(Key[A-Z]|Digit[0-9]|Space)$/.test(event.code)) return null;
  return [
    event.metaKey && 'Cmd', event.ctrlKey && 'Ctrl', event.altKey && 'Opt',
    event.shiftKey && 'Shift', event.code.replace(/^(Key|Digit)/, '')
  ].filter(Boolean).join('+');
}

function shortcutFields(host, current, icon, error) {
  const values = {};
  for (const [id, label] of Object.entries(commands)) {
    const row = document.createElement('div');
    row.className = 'cp-row';
    row.innerHTML = `
      <label for="cp-key-${id}">${label}</label>
      <div class="cp-key">
        <input readonly id="cp-key-${id}" placeholder="点击录制" spellcheck="false">
        <button type="button" class="icon-button" aria-label="清除${label}快捷键">${icon('close', 14)}</button>
      </div>`;
    const input = row.querySelector('input');
    const clear = row.querySelector('button');
    function set(value) {
      values[id] = value;
      input.value = value.split('+').map(part => keys[part.toLowerCase()] || part.toUpperCase()).join(' ');
      clear.disabled = !value;
    }
    input.onkeydown = event => {
      if (event.key === 'Escape' || event.key === 'Tab') return;
      event.preventDefault();
      if (event.repeat || /^(Control|Alt|Shift|Meta)$/.test(event.key)) return;
      const value = shortcut(event);
      if (value === null) return error('请用 ⌘、⌃ 或 ⌥ 搭配字母、数字或空格。');
      set(value);
      error(conflict());
    };
    clear.onclick = () => {
      set('');
      input.focus();
      error(conflict());
    };
    set(current[id] || '');
    host.append(row);
  }

  function conflict() {
    const used = new Map();
    for (const [id, value] of Object.entries(values)) {
      if (!value) continue;
      const combination = value.toLowerCase().split('+').sort().join('+');
      if (used.has(combination)) return '「' + used.get(combination) + '」和「' + commands[id] + '」的快捷键重复。';
      used.set(combination, commands[id]);
    }
    return '';
  }
  return { values, conflict };
}

export function openSettings(container, settings, { save, icon, notify }) {
  const dialog = document.createElement('dialog');
  dialog.className = 'clip-prefs';
  dialog.setAttribute('aria-labelledby', 'cp-title');
  dialog.innerHTML = `
    <form>
      <div class="cp-head">
        <h2 id="cp-title">剪贴板历史设置</h2>
        <button type="button" class="icon-button" data-cancel aria-label="关闭">${icon('close')}</button>
      </div>
      <div class="cp-tabs" role="group" aria-label="设置分类">
        <button type="button" data-page-name="general" autofocus>${icon('sliders', 15)}记录与粘贴</button>
        <button type="button" data-page-name="keys">${icon('keyboard', 15)}快捷键</button>
        <button type="button" data-page-name="privacy">${icon('shield', 15)}隐私与排除</button>
      </div>
      <div class="cp-body">
        <section data-pane="general">
          <label class="cp-row">保留期限
            <select name="days">
              <option value="1">1 天</option><option value="7">7 天</option>
              <option value="30">30 天</option><option value="90">90 天</option>
              <option value="180">180 天</option><option value="365">365 天</option>
              <option value="0">不限时间</option>
            </select>
          </label>
          <p>最多保留 500 条，容量上限为 96 MiB。超限时自动清理较早的未固定记录。固定项不过期。</p>
          <label class="cp-confirm" hidden><input type="checkbox" name="confirm"><span></span></label>
          <label class="cp-row">自动识别图片文字
            <select name="ocr"><option value="off">关闭</option><option value="fast">快速</option><option value="accurate">精确</option></select>
          </label>
          <p>在本机识别新图片中的文字，方便搜索。精确模式适合中文和小字。</p>
          <hr>
          <label class="cp-row">按下回车键时
            <select name="primary"><option value="paste">粘贴到原应用</option><option value="copy">复制到剪贴板</option></select>
          </label>
          <label class="cp-row">优先粘贴纯文本<input type="checkbox" name="plain"></label>
          <label class="cp-row">复制或粘贴后移到列表顶部<input type="checkbox" name="reorder"></label>
        </section>
        <section data-pane="keys" hidden>
          <p>开启记录后，全局快捷键生效。点击录制框，按住 ⌘、⌃ 或 ⌥ 再按字母、数字或空格，可同时按 ⇧。</p>
          <div data-hotkeys></div>
          <hr>
          <label class="cp-row">顺序粘贴重置间隔
            <select name="timeout"><option value="30">30 秒</option><option value="60">1 分钟</option><option value="180">3 分钟</option></select>
          </label>
          <p>每次粘贴下一条更早的记录。超过间隔或复制新内容后，从最新一条重新开始。</p>
          <label class="cp-row">顺序粘贴时在文本末尾换行<input type="checkbox" name="newline"></label>
        </section>
        <section data-pane="privacy" hidden>
          <p>历史记录在本机加密保存。暂停记录不会清空历史。</p>
          <label class="cp-row">记录其他 Apple 设备复制的内容<input type="checkbox" name="allowRemote"></label>
          <p>开启后可能通过系统通用剪贴板下载内容。</p>
          <hr>
          <h3>排除应用</h3>
          <p>自动跳过带有私密标记的内容和常见密码管理器。无法识别所有密码，请将需要保密的应用加入此列表。</p>
          <div class="cp-add">
            <button type="button" class="light-button" data-pick>选择应用…</button>
            <input name="bundle" aria-label="应用 Bundle ID" placeholder="或输入 Bundle ID" autocomplete="off" spellcheck="false">
            <button type="button" class="light-button" data-add>添加</button>
          </div>
          <ul aria-label="已排除的应用"></ul>
        </section>
      </div>
      <div class="cp-actions">
        <span role="alert"></span>
        <button type="button" data-cancel class="light-button">取消</button>
        <button type="submit" class="primary-button">保存</button>
      </div>
    </form>`;
  const find = selector => dialog.querySelector(selector);
  const form = find('form');
  const fields = form.elements;
  const error = message => { find('[role=alert]').textContent = message; };
  const hotkeys = shortcutFields(find('[data-hotkeys]'), settings.hotkeys, icon, error);
  const tabs = dialog.querySelectorAll('[data-page-name]');
  function show(page) {
    for (const tab of tabs) tab.setAttribute('aria-pressed', String(tab.dataset.pageName === page));
    for (const pane of dialog.querySelectorAll('[data-pane]')) pane.hidden = pane.dataset.pane !== page;
    find('.cp-body').scrollTop = 0;
    error('');
  }
  for (const tab of tabs) tab.onclick = () => show(tab.dataset.pageName);
  for (const select of form.querySelectorAll('select')) select.value = settings[select.name];
  const toggles = form.querySelectorAll('input[type=checkbox]:not([name=confirm])');
  for (const toggle of toggles) toggle.checked = settings[toggle.name];
  fields.days.onchange = () => {
    const days = Number(fields.days.value);
    find('.cp-confirm').hidden = !days || days >= (settings.days || Infinity);
    find('.cp-confirm span').textContent = '确认保存后清理超过 ' + days + ' 天的未固定记录';
    fields.confirm.checked = false;
    error('');
  };

  const excluded = settings.excluded.slice();
  function renderApps() {
    const list = find('ul');
    list.replaceChildren();
    excluded.forEach((id, index) => {
      const item = document.createElement('li');
      const remove = document.createElement('button');
      remove.type = 'button';
      remove.className = 'icon-button';
      remove.setAttribute('aria-label', '移除 ' + id);
      remove.innerHTML = icon('close', 15);
      remove.onclick = () => {
        excluded.splice(index, 1);
        renderApps();
        error('');
      };
      item.append(id, remove);
      list.append(item);
    });
  }
  function add(id) {
    if (!/^[A-Za-z0-9._-]{1,255}$/.test(id)) return error('Bundle ID 仅支持英文字母、数字、点、横杠和下划线，最多 255 个字符。');
    if (excluded.some(value => value.toLowerCase() === id.toLowerCase())) return error('此应用已在排除列表中。');
    if (excluded.length >= 256) return error('最多可排除 256 个应用。');
    excluded.unshift(id);
    renderApps();
    error('');
    return true;
  }
  function addInput() {
    if (!add(fields.bundle.value.trim())) return false;
    fields.bundle.value = '';
    return true;
  }
  fields.bundle.onkeydown = event => {
    if (event.key !== 'Enter' || event.isComposing) return;
    event.preventDefault();
    addInput();
  };
  find('[data-add]').onclick = addInput;
  const picker = find('[data-pick]');
  const invoke = window.__TAURI__?.core?.invoke;
  picker.hidden = !invoke;
  picker.onclick = async () => {
    picker.disabled = true;
    try {
      const app = await invoke('mouse_pick_app');
      if (app.error) error(app.error);
      else if (app.id) add(app.id);
    } catch (e) {
      error(e.message || String(e));
    } finally {
      picker.disabled = false;
    }
  };

  for (const button of dialog.querySelectorAll('[data-cancel]')) button.onclick = () => dialog.close();
  dialog.onclose = () => dialog.remove();
  dialog.onkeydown = event => event.stopPropagation();
  dialog.oncancel = event => { if (form.inert) event.preventDefault(); };
  form.onsubmit = async event => {
    event.preventDefault();
    if (form.inert || picker.disabled) return;
    if (!find('.cp-confirm').hidden && !fields.confirm.checked) {
      show('general');
      fields.confirm.focus();
      return error('请确认缩短保留期限会清理旧记录。');
    }
    if (hotkeys.conflict()) {
      show('keys');
      return error(hotkeys.conflict());
    }
    if (fields.bundle.value.trim()) {
      show('privacy');
      if (!addInput()) return fields.bundle.focus();
    }
    const patch = { hotkeys: hotkeys.values, excluded };
    for (const select of form.querySelectorAll('select')) {
      patch[select.name] = ['days', 'timeout'].includes(select.name) ? Number(select.value) : select.value;
    }
    for (const toggle of toggles) patch[toggle.name] = toggle.checked;
    form.inert = true;
    try {
      await save(patch);
      dialog.close();
      notify('剪贴板设置已保存');
    } catch (e) {
      error(e.message || String(e));
    } finally {
      form.inert = false;
    }
  };
  show('general');
  renderApps();
  container.append(dialog);
  dialog.showModal();
  return dialog;
}
