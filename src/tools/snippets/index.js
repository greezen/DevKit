import { normalizeTrigger, previewStore, triggerPattern } from './store.js';
import './style.css';

const kinds = {
  text: ['纯文本', '按原样插入文本，保留换行和空格。'],
  python: ['Python', '需要 Python 3。用 print() 输出要插入的文本。'],
  php: ['PHP', '使用本机 PHP CLI 的 php 命令运行完整文件。可用 <?php 开头，用 echo 输出文本。找不到 php 时，请安装 PHP CLI，将其目录加入 PATH 后重启 DevKit。', '<?php\necho PHP_VERSION;'],
  javascript: ['JavaScript', '需要 Node.js。脚本按 CommonJS 执行，可用 process.stdout.write() 输出。'],
  shell: ['Shell', 'macOS 和 Linux 使用 /bin/sh，Windows 使用 cmd.exe。请按当前系统编写脚本。'],
  powershell: ['PowerShell', '需要 pwsh，Windows 也支持 Windows PowerShell。用 Write-Output 输出文本。']
};

const errorText = err => typeof err === 'string' ? err : err?.message || '操作失败，请重试。';
const blank = () => ({ id: crypto.randomUUID(), name: '', trigger: '', kind: 'text', body: '', enabled: true });

function mount(container, { icon, copy, notify }) {
  const invoke = window.__TAURI__?.core?.invoke;
  const store = invoke ? {
    list: () => invoke('list_snippets'),
    save: snippet => invoke('save_snippet', { snippet }),
    remove: id => invoke('delete_snippet', { id }),
    render: id => invoke('render_snippet', { id })
  } : previewStore(window.localStorage);

  container.innerHTML = `
    <section class="phr-module">
      <div class="phr-engine">
        <div class="phr-engine-icon">${icon('keyboard', 20)}</div>
        <div class="phr-engine-copy"><h2>全局展开 <span data-engine-state></span></h2><p data-engine-info role="status"></p></div>
        <div class="phr-engine-actions"><button type="button" class="light-button" data-engine-retry hidden>重试启动</button>
        <button type="button" class="light-button" data-engine-toggle disabled>开启全局展开</button></div>
      </div>
      <div class="phr-grid">
        <section class="phr-card phr-library">
          <header><h2>短语库 <span data-count></span></h2><button type="button" class="light-button" data-new>新建</button></header>
          <label class="phr-search">${icon('search', 15)}<input type="search" aria-label="搜索短语" placeholder="搜索名称或缩写" autocomplete="off"></label>
          <div data-list class="phr-list" aria-label="已保存的短语"></div>
          <button type="button" class="plain-button" data-reload hidden>重试读取</button>
        </section>
        <form class="phr-card phr-editor">
          <header><h2 data-heading>新建短语</h2><button type="button" class="plain-button phr-delete" data-delete hidden>删除</button></header>
          <fieldset class="phr-fields">
            <div class="phr-pair">
              <label>名称<input name="name" placeholder="例如：今天的日期" required autocomplete="off"></label>
              <label>缩写<input name="trigger" placeholder=":today" required autocomplete="off" autocapitalize="off" spellcheck="false"></label>
            </div>
            <p class="phr-hint">冒号后可用 1–32 个英文字母、数字、下划线或连字符。全角、半角可混用，字母区分大小写。</p>
            <div class="phr-pair"><label>类型<select name="kind"></select></label>
              <label class="phr-checkbox"><input name="enabled" type="checkbox">启用此短语</label>
            </div>
            <label><span data-body-label>文本内容</span><textarea name="body" rows="7" spellcheck="false"></textarea></label>
            <div class="phr-hint" data-kind-info></div>
            <div class="phr-actions"><button type="submit" class="primary-button">保存短语</button>
              <button type="button" class="light-button" data-run></button></div>
          </fieldset>
          <p class="phr-feedback" data-feedback role="status"></p>
          <div class="phr-output" hidden><h3>本次结果</h3><pre tabindex="0"></pre></div>
        </form>
      </div>
      <dialog><form method="dialog"><h3 data-prompt></h3><div class="phr-actions"><button class="light-button" value="cancel" autofocus>取消</button>
        <button class="primary-button" value="accept" data-accept></button></div></form></dialog>
    </section>`;

  const find = selector => container.querySelector(selector);
  const form = find('.phr-editor');
  const { name, trigger, kind, body, enabled } = form.elements;
  const run = find('[data-run]');
  const search = find('.phr-search input');
  const dialog = find('dialog');
  const engineToggle = find('[data-engine-toggle]');
  const engineRetry = find('[data-engine-retry]');
  const info = find('[data-engine-info]');
  for (const [value, [label]] of Object.entries(kinds)) kind.add(new Option(label, value));
  let records = [];
  let current = blank();
  let loaded = false;
  let busy = false;
  let alive = true;
  let afterConfirm;
  let engine;
  let changingEngine = false;
  let statusRevision = 0;
  let unlisten;
  let stopLibrary;

  function feedback(text, error = false) {
    find('[data-feedback]').textContent = text;
    find('[data-feedback]').classList.toggle('phr-error', error);
  }
  function draft() {
    return { id: current.id, name: name.value, trigger: trigger.value, kind: kind.value, body: body.value, enabled: enabled.checked };
  }
  function dirty() {
    const values = draft();
    return Object.keys(values).some(key => values[key] !== current[key]);
  }
  function updateControls() {
    const saved = records.some(item => item.id === current.id);
    find('.phr-fields').disabled = busy || !loaded;
    find('[data-delete]').hidden = !saved;
    find('[data-delete]').disabled = busy;
    find('[data-new]').disabled = busy || !loaded;
    find('[data-heading]').textContent = saved ? '编辑短语' : '新建短语';
    run.textContent = kind.value === 'text' ? '复制文本' : '运行并复制';
    run.disabled = busy || !saved || dirty() || !enabled.checked || (!invoke && kind.value !== 'text');
    run.title = !invoke && kind.value !== 'text' ? '请在桌面版运行脚本' : '使用已保存且已启用的短语';
  }
  function showKind() {
    const script = kind.value !== 'text';
    find('[data-body-label]').textContent = script ? '脚本内容' : '文本内容';
    const [, hint, example] = kinds[kind.value];
    body.placeholder = example ?? (script ? '在此输入脚本' : '输入要展开的文本…');
    find('[data-kind-info]').textContent = script
      ? `${hint} 启用全局展开后，输入完整缩写将执行脚本，插入标准输出（stdout）。` : hint;
  }
  function showList() {
    const list = find('[data-list]');
    list.replaceChildren();
    find('[data-count]').textContent = String(records.length);
    const query = search.value.trim().toLowerCase();
    const triggerQuery = normalizeTrigger(query);
    for (const item of records.filter(row => row.name.toLowerCase().includes(query) || row.trigger.toLowerCase().includes(triggerQuery))) {
      const button = document.createElement('button');
      button.type = 'button';
      button.className = 'phr-item';
      button.disabled = busy;
      if (item.id === current.id) button.setAttribute('aria-current', 'true');
      const title = document.createElement('strong');
      title.textContent = item.name;
      const state = document.createElement('span');
      state.className = item.enabled ? 'phr-on' : 'phr-off';
      state.textContent = item.enabled ? '启用' : '停用';
      const abbreviation = document.createElement('code');
      abbreviation.textContent = item.trigger;
      button.append(title, state, abbreviation);
      button.onclick = () => {
        if (item.id !== current.id) switchTo(() => edit(item));
      };
      list.append(button);
    }
    if (!list.childElementCount) {
      const message = document.createElement('p');
      message.className = 'phr-empty';
      message.textContent = !loaded ? '等待读取短语库' : query ? '没有匹配的短语' : '保存第一条短语后，会显示在这里。';
      list.append(message);
    }
  }
  function edit(item) {
    current = item;
    name.value = item.name;
    trigger.value = item.trigger;
    kind.value = item.kind;
    body.value = item.body;
    enabled.checked = item.enabled;
    feedback('');
    find('.phr-output').hidden = true;
    showKind();
    updateControls();
    showList();
  }
  function confirmChoice(prompt, action, callback) {
    afterConfirm = callback;
    find('[data-prompt]').textContent = prompt;
    find('[data-accept]').textContent = action;
    dialog.returnValue = '';
    dialog.showModal();
  }
  function switchTo(callback) {
    if (dirty()) confirmChoice('放弃当前未保存的修改？', '放弃修改', callback);
    else callback();
  }
  dialog.querySelector('form').onsubmit = event => {
    event.preventDefault();
    const callback = afterConfirm;
    afterConfirm = undefined;
    dialog.close();
    if (alive && event.submitter?.value === 'accept') callback?.();
  };
  dialog.oncancel = () => { afterConfirm = undefined; };
  function during(operation) {
    if (busy) return;
    busy = true;
    updateControls();
    showList();
    return Promise.resolve().then(operation).catch(err => {
      if (alive) feedback(errorText(err), true);
    }).finally(() => {
      busy = false;
      if (alive) { updateControls(); showList(); }
    });
  }
  async function load() {
    find('[data-reload]').hidden = true;
    try {
      const rows = await store.list();
      if (!alive) return;
      records = rows;
      loaded = true;
      edit(rows[0] || blank());
    } catch (err) {
      find('[data-reload]').hidden = false;
      throw err;
    }
  }
  find('[data-reload]').onclick = () => during(load);
  find('[data-new]').onclick = () => switchTo(() => { edit(blank()); name.focus(); });
  search.oninput = showList;
  form.oninput = () => {
    feedback('');
    find('.phr-output').hidden = true;
    showKind();
    updateControls();
  };
  form.onsubmit = event => {
    event.preventDefault();
    const item = draft();
    item.name = item.name.trim();
    item.trigger = normalizeTrigger(item.trigger.trim());
    if (!item.name) { name.focus(); feedback('请输入短语名称。', true); return; }
    if (!triggerPattern.test(item.trigger)) { trigger.focus(); feedback('缩写格式无效，例如 :today。', true); return; }
    during(async () => {
      const saved = await store.save(item);
      if (!alive) return;
      const previous = records.findIndex(row => row.id === saved.id);
      if (previous < 0) records.unshift(saved);
      else records[previous] = saved;
      edit(saved);
      feedback('已保存');
    });
  };
  find('[data-delete]').onclick = () => confirmChoice(`删除“${current.name}”？`, '删除短语', () => during(async () => {
    await store.remove(current.id);
    if (!alive) return;
    records = records.filter(row => row.id !== current.id);
    edit(records[0] || blank());
    feedback('已删除');
  }));
  run.onclick = () => during(async () => {
    feedback(kind.value === 'text' ? '正在读取文本…' : '正在运行脚本…');
    find('.phr-output').hidden = true;
    const output = await store.render(current.id);
    if (!alive) return;
    find('.phr-output pre').textContent = output || '（空文本）';
    find('.phr-output').hidden = false;
    try {
      await copy(output);
      if (alive) { feedback('已复制到剪贴板'); notify('已复制结果'); }
    } catch (err) {
      if (alive) feedback(`复制失败，可选中下方结果复制。${errorText(err)}`, true);
    }
  });

  function displayEngine(status) {
    engine = status;
    const badge = find('[data-engine-state]');
    badge.className = status?.active ? 'phr-active' : '';
    badge.textContent = !invoke ? '浏览器预览' : !status ? '状态未知' : status.active ? '运行中'
      : status.supported === false ? '当前环境不可用' : status.enabled ? '尚未运行' : '已关闭';
    info.textContent = !invoke ? '短语仅保存在当前浏览器。全局展开和脚本执行需要桌面版。'
      : status?.message || (status?.active ? '在其他应用输入完整缩写即可展开。' : '开启后，在其他应用输入完整缩写即可展开。');
    if (status?.platform === 'linux' && status.supported) {
      info.textContent += ' X11 展开时会将结果写入系统剪贴板。';
    }
    engineToggle.textContent = status?.enabled ? '关闭全局展开' : '开启全局展开';
    engineToggle.disabled = !invoke || !status || changingEngine || (status.supported === false && !status.enabled);
    engineRetry.textContent = status ? '重试启动' : '刷新状态';
    engineRetry.hidden = !invoke || Boolean(status && (!status.enabled || status.active || status.supported === false));
    engineRetry.disabled = changingEngine;
  }
  async function refreshStatus() {
    if (!invoke || changingEngine) return;
    const revision = ++statusRevision;
    try {
      const status = await invoke('expansion_status');
      if (alive && revision === statusRevision) displayEngine(status);
    } catch (err) {
      if (alive && revision === statusRevision) {
        displayEngine(null);
        info.textContent = `无法读取全局展开状态。${errorText(err)}`;
      }
    }
  }
  async function changeEngine(next) {
    changingEngine = true;
    statusRevision++;
    displayEngine(engine);
    try {
      const status = await invoke('set_expansion_enabled', { enabled: next });
      if (alive) displayEngine(status);
    } catch (err) {
      if (alive) feedback(errorText(err), true);
    } finally {
      changingEngine = false;
      if (alive) { displayEngine(engine); await refreshStatus(); }
    }
  }
  engineToggle.onclick = () => changeEngine(!engine.enabled);
  engineRetry.onclick = () => engine ? changeEngine(true) : refreshStatus();
  const events = window.__TAURI__?.event;
  if (events) {
    // A new clipboard snippet can be saved while this editor is detached.
    // Refresh its list only, keeping any unsaved text and selection intact.
    events.listen('devkit://snippets-changed', async () => {
      if (!alive || busy || !loaded) return;
      try {
        const rows = await store.list();
        if (!alive || busy) return;
        records = rows;
        showList();
      } catch (error) {
        if (alive) feedback(errorText(error), true);
      }
    }).then(stop => {
      if (alive) stopLibrary = stop; else stop();
    }).catch(() => {});
    events.listen('devkit://expansion-status-changed', refreshStatus).then(stop => {
      if (alive) unlisten = stop; else stop();
    }).catch(() => {
      if (alive) refreshStatus();
    });
  }
  window.addEventListener('focus', refreshStatus);
  displayEngine(null);
  refreshStatus();
  edit(current);
  during(load);
  return () => {
    alive = false;
    afterConfirm = undefined;
    if (dialog.open) dialog.close();
    window.removeEventListener('focus', refreshStatus);
    unlisten?.();
    stopLibrary?.();
  };
}

export default {
  id: 'snippets', title: '全局短语', subtitle: '管理文本与脚本短语，在其他应用中输入缩写即可展开。',
  icon: 'snippets', order: 90, group: '效率工具', mount,
  async deactivate() {
    const invoke = window.__TAURI__?.core?.invoke;
    if (invoke) await invoke('set_expansion_enabled', { enabled: false });
  }
};
