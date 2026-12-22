import './style.css';
import { actions, byteSize, colorCode, entryTitle, formats, keyAction, relativeTime, types } from './model.js';
import { choose, editDialog } from './dialogs.js';
import { openSettings } from './settings.js';

const invoke = window.__TAURI__?.core?.invoke;
const request = (op, data = {}) => invoke('clipboard_history', { request: { op, ...data } });
const typeIcons = { text: 'file', file: 'package', image: 'scan', link: 'url', color: 'grid', email: 'output' };
const dateFormat = new Intl.DateTimeFormat('zh-CN', { dateStyle: 'medium', timeStyle: 'medium' });

function mount(container, { icon, primaryKey, notify, panel = false }) {
  container.innerHTML = `
    <div class="clip-shell">
      <header class="clip-toolbar" ${panel ? 'data-tauri-drag-region' : ''}>
        <label>${icon('search', 20)}<input type="search" aria-label="搜索剪贴板历史" placeholder="搜索名称、内容或来源应用" autocomplete="off" spellcheck="false"></label>
        <button class="plain-button" data-action="filter" title="按类型筛选" aria-haspopup="dialog"><span>全部类型</span>${icon('down', 15)}<kbd>${primaryKey} P</kbd></button>
        <i></i>
        <button class="plain-button" data-action="toggle" disabled><b></b><span>载入中</span></button>
        <button class="icon-button" data-action="settings" aria-label="剪贴板设置" title="剪贴板设置" disabled>${icon('sliders', 18)}</button>
        ${panel ? `<button class="icon-button" data-action="favorite">${icon('star', 17)}</button>
        <button class="icon-button" data-action="closePanel" aria-label="关闭剪贴板窗口" title="关闭窗口 (Esc)">${icon('close', 17)}</button>` : ''}
      </header>
      <div class="clip-error" role="alert" hidden><span></span><button class="light-button" data-action="retry">重试</button></div>
      <div class="clip-error clip-access" hidden>
        <span>自动粘贴需要「辅助功能」权限。未授权时仍可复制，再手动粘贴。</span>
        <button class="light-button" data-action="requestPasteAccess">授权自动粘贴</button>
      </div>
      <div class="clip-panes" hidden>
        <div class="clip-list" id="clip-items" role="listbox" aria-label="剪贴板历史记录" tabindex="0"></div>
        <section class="clip-detail" aria-label="内容预览">
          <header><span></span><strong></strong><button class="plain-button" data-action="pin" title="置顶记录">${icon('star', 15)}<span></span></button></header>
          <div class="clip-preview"></div><dl></dl>
        </section>
      </div>
      <div class="clip-empty">
        <div class="clip-emblem">${icon('clipboard', 37)}</div>
        <h2>正在载入剪贴板历史</h2>
        <p></p>
        <button class="primary-button" hidden></button>
      </div>
      <footer class="clip-footer">
        <span role="status"></span>
        <button class="plain-button" data-action="copy" hidden>${icon('copy', 15)}复制<kbd>${primaryKey} ↵</kbd></button>
        <button class="primary-button" data-action="paste" hidden><span>粘贴</span><kbd>↵</kbd></button>
        <i></i>
        <button class="plain-button" data-action="actions" aria-haspopup="dialog" disabled>操作<kbd>${primaryKey} K</kbd></button>
      </footer>
    </div>`;

  const shell = container.firstElementChild;
  const find = selector => shell.querySelector(selector);
  const control = name => find('[data-action="' + name + '"]');
  const search = find('input');
  const list = find('.clip-list');
  const panes = find('.clip-panes');
  const empty = find('.clip-empty');
  const detail = find('.clip-detail');
  const preview = find('.clip-preview');
  const status = find('[role=status]');
  const errorBar = find('[role=alert]');
  const toggle = control('toggle');
  const filter = control('filter');
  const copy = control('copy');
  const paste = control('paste');
  const pin = control('pin');
  const menu = control('actions');
  const settingsButton = control('settings');
  let settings, target, selected, full, unsubscribe, timer;
  let targetPid = 0;
  let focusSearch = true;
  let items = [];
  let total = 0;
  let kind = 'all';
  let revision = 0;
  let previewRevision = 0;
  let busy = false;
  let ready = false;
  let alive = true;
  let dismissed = false;
  const visible = () => alive && !dismissed && container.isConnected && !document.hidden;
  const tell = message => { if (visible()) notify(message); };

  function error(message) {
    errorBar.hidden = !message;
    errorBar.firstElementChild.textContent = message || '';
  }

  function emptyState(title, text, action, label) {
    empty.hidden = false;
    panes.hidden = true;
    empty.querySelector('h2').textContent = title;
    empty.querySelector('p').textContent = text;
    const button = empty.querySelector('button');
    button.hidden = !action;
    button.dataset.action = action || '';
    button.textContent = label || '';
  }

  function controls() {
    const available = ready && !busy;
    const on = settings?.enabled;
    search.disabled = filter.disabled = !settings || !total;
    if (focusSearch && !search.disabled && visible() && !document.querySelector('dialog[open]')) {
      search.focus({ preventScroll: true });
      focusSearch = false;
    }
    settingsButton.disabled = toggle.disabled = !settings || busy;
    menu.disabled = !available || !total;
    toggle.classList.toggle('is-on', !!on);
    toggle.lastElementChild.textContent = on ? '记录中' : '未开启';
    toggle.title = on ? '暂停记录' : '开启记录';
    toggle.setAttribute('aria-label', toggle.title);
    toggle.setAttribute('aria-pressed', String(!!on));
    filter.firstElementChild.textContent = types[kind];
    copy.hidden = paste.hidden = !selected;
    pin.disabled = copy.disabled = paste.disabled = !available || !selected;
    const isPaste = settings?.primary === 'paste';
    paste.className = isPaste ? 'primary-button' : 'plain-button';
    copy.className = isPaste ? 'plain-button' : 'primary-button';
    copy.lastElementChild.textContent = isPaste ? primaryKey + ' ↵' : '↵';
    paste.lastElementChild.hidden = !isPaste;
    paste.firstElementChild.textContent = target ? '粘贴到 ' + target : '粘贴';
    paste.title = target ? '粘贴到 ' + target : '粘贴到前一个应用';
    status.textContent = busy ? '处理中…' : !settings ? '仅限 macOS 桌面版' :
      items.length === total ? '共 ' + total + ' 条记录' : items.length + ' / ' + total + ' 条记录';
  }

  function renderList() {
    const fragment = document.createDocumentFragment();
    let group;
    for (const [index, item] of items.entries()) {
      const heading = item.pinned ? '已置顶' : '最近';
      if (group !== heading) {
        group = heading;
        const label = document.createElement('div');
        label.className = 'clip-group';
        label.textContent = heading;
        fragment.append(label);
      }
      const row = document.createElement('div');
      row.id = 'clip-row-' + index;
      row.dataset.index = index;
      row.setAttribute('role', 'option');
      row.setAttribute('aria-selected', 'false');
      row.innerHTML = `<span class="clip-symbol">${icon(typeIcons[item.kind], 16)}</span>
        <strong></strong><small></small><time></time>`;
      row.firstElementChild.classList.add('clip-' + item.kind);
      if (item.kind === 'color' && colorCode(item.text)) {
        row.firstElementChild.style.backgroundColor = colorCode(item.text);
        row.firstElementChild.replaceChildren();
      }
      row.querySelector('strong').textContent = entryTitle(item);
      row.querySelector('small').textContent = [item.app, types[item.kind]].filter(Boolean).join(' · ');
      row.querySelector('time').textContent = relativeTime(item.lastUsed);
      fragment.append(row);
    }
    list.replaceChildren(fragment);
  }

  function renderDetail(item) {
    preview.replaceChildren();
    if (item.kind === 'image' && item.png) {
      const img = new Image();
      img.src = 'data:image/png;base64,' + item.png;
      img.alt = '剪贴板图片预览';
      preview.append(img);
    } else if (item.kind === 'color' && colorCode(item.text)) {
      const swatch = document.createElement('div');
      swatch.className = 'clip-swatch';
      swatch.style.backgroundColor = colorCode(item.text);
      preview.append(swatch);
    }
    if (item.text || item.ocr) {
      const body = document.createElement('pre');
      body.textContent = item.ocr || item.text;
      preview.append(body);
    }
    if (!preview.childElementCount) preview.textContent = '暂无可用预览';
    const dl = detail.querySelector('dl');
    const meta = (label, value) => {
      const dt = document.createElement('dt');
      dt.textContent = label;
      const dd = document.createElement('dd');
      dd.textContent = value;
      dl.append(dt, dd);
    };
    if (item.app || item.source) meta('来源', item.app || item.source);
    meta('复制时间', dateFormat.format(item.created));
    if (item.lastUsed !== item.created) meta('上次使用', dateFormat.format(item.lastUsed));
    const info = [];
    if (item.width && item.height) info.push(item.width + ' × ' + item.height + ' px');
    if (item.count > 1) info.push(item.count + ' 项');
    if (item.text && item.kind !== 'file') info.push(item.text.length.toLocaleString() + ' 个字符');
    info.push(byteSize(item.bytes));
    meta('内容', info.join(' · '));
    const extra = item.formats.filter(f => f !== 'original').map(f => formats[f]).filter(Boolean);
    if (extra.length) meta('可用格式', extra.join('、'));
  }

  async function select(item) {
    const token = ++previewRevision;
    selected = item;
    full = null;
    controls();
    list.querySelector('[aria-selected=true]')?.setAttribute('aria-selected', 'false');
    list.removeAttribute('aria-activedescendant');
    preview.replaceChildren();
    detail.querySelector('dl').replaceChildren();
    const heading = detail.querySelector('strong');
    heading.textContent = item ? entryTitle(item) : '';
    if (!item) return;
    const row = list.querySelector('[data-index="' + items.indexOf(item) + '"]');
    row.setAttribute('aria-selected', 'true');
    list.setAttribute('aria-activedescendant', row.id);
    row.scrollIntoView({ block: 'nearest' });
    detail.querySelector('header > span').textContent = types[item.kind];
    pin.title = item.pinned ? '取消置顶' : '置顶';
    pin.lastElementChild.textContent = pin.title;
    pin.setAttribute('aria-pressed', String(item.pinned));
    preview.textContent = '正在加载预览…';
    try {
      const data = await request('detail', { id: item.id });
      if (token !== previewRevision || !visible()) return;
      full = data;
      renderDetail(data);
    } catch (err) {
      if (token === previewRevision && visible()) preview.textContent = err.message || String(err);
    }
  }

  async function refresh({ retry = false } = {}) {
    if (!visible()) return;
    clearTimeout(timer);
    const token = ++revision;
    try {
      const data = invoke ? await request('list', { query: search.value.trim(), kind, retry }) : { supported: false };
      if (revision !== token || !visible()) return;
      if (!data.supported) {
        settings = null;
        controls();
        emptyState('在 Mac 上使用剪贴板历史', '请在 macOS 桌面版中开启记录。当前环境不会读取剪贴板。');
        return;
      }
      settings = data.settings;
      target = data.target;
      targetPid = data.targetPid || 0;
      total = data.total;
      items = data.items;
      find('.clip-access').hidden = data.canPaste !== false || (!total && !settings.enabled);
      if (!total) {
        search.value = '';
        kind = 'all';
      }
      ready = true;
      error(data.error);
      if (!items.length) {
        if (total) emptyState('没有匹配的记录', '试试其他关键词，或移除类型筛选。', 'resetSearch', '显示全部记录');
        else if (settings.enabled) emptyState('等待第一次复制', '复制文本、图片或文件后，内容会出现在这里。');
        else emptyState('找回之前复制的内容', '开启后，从下一次复制开始记录。历史在本机加密保存，可在设置中排除应用。', 'toggle', '开启剪贴板历史');
      } else {
        panes.hidden = false;
        empty.hidden = true;
      }
      renderList();
      await select(items.find(item => item.id === selected?.id) || items[0]);
    } catch (err) {
      if (revision !== token || !visible()) return;
      ready = false;
      error(err.message || String(err));
      controls();
      if (!items.length) emptyState('无法加载剪贴板历史', '请检查本机存储权限或重试。');
    }
  }

  // Opening history may also trigger focus, visibility and list updates.
  // Invalidate the old selection before any of these requests can win.
  function resetSelection() {
    ready = false;
    selected = full = null;
    targetPid = 0;
    previewRevision++;
    revision++;
    controls();
  }

  function searchNow() {
    resetSelection();
    clearTimeout(timer);
    timer = setTimeout(refresh, 80);
  }

  function resetSearch() {
    search.value = '';
    kind = 'all';
    search.focus();
    searchNow();
  }

  async function configure(patch) {
    await request('configure', { settings: patch });
    await refresh();
  }

  function form(type, item) {
    editDialog(container, type, item, async fields => {
      const id = item?.id;
      if (type === 'snippet') {
        await invoke('save_snippet', { snippet: {
          id: '', kind: 'text', enabled: false, name: fields.title.value.trim(),
          trigger: fields.trigger.value.trim(), body: item.text
        } });
        tell('已保存到全局短语');
        return;
      }
      if (type === 'clear') await request(type, { minutes: Number(fields.minutes.value), includePinned: fields.includePinned.checked });
      if (type === 'delete') await request(type, { id });
      if (type === 'rename') await request(type, { id, name: fields.title.value.trim() });
      if (type === 'edit') await request(type, { id, text: fields.text.value });
      await refresh();
    });
  }

  async function execute(action, item = selected, destination = targetPid) {
    if (!visible() || busy) return;
    if (action === 'closePanel') {
      try { await request('dismissPanel'); }
      catch (err) { tell(err.message || String(err)); }
      return;
    }
    if (action === 'retry') return refresh({ retry: true });
    if (action === 'resetSearch') return resetSearch();
    if (action === 'settings') {
      openSettings(container, settings, { save: configure, icon, notify });
      return;
    }
    if (action === 'filter') {
      const choices = Object.entries(types).map(([id, label]) => ({ id, label, shortcut: kind === id ? '✓' : '' }));
      choose(container, '按类型筛选', choices, icon, id => {
        kind = id;
        searchNow();
        search.focus();
      });
      return;
    }
    if (action === 'actions') {
      choose(container, '搜索操作', actions(item, settings, target, primaryKey), icon, id => execute(id, item, destination));
      return;
    }
    if (action === 'primary') action = settings.primary;
    if (['clear', 'delete', 'edit', 'rename', 'snippet'].includes(action)) {
      const data = full?.id === item?.id ? full : null;
      if (['snippet', 'edit'].includes(action) && !data) return tell('请等待预览加载完成');
      return form(action, data || item);
    }

    busy = true;
    controls();
    try {
      if (action === 'requestPasteAccess') {
        const { canPaste } = await request(action);
        await refresh();
        if (!canPaste) tell('请在「系统设置 → 隐私与安全性 → 辅助功能」中允许当前 DevKit。');
      } else if (action === 'toggle') {
        await configure({ enabled: !settings.enabled });
      } else if (['next', 'reset'].includes(action)) {
        await request(action, action === 'next' ? { targetPid: destination } : {});
        if (action === 'reset') tell('已重置粘贴顺序');
      } else if (item) {
        const id = item.id;
        if (['qr', 'ocr'].includes(action)) {
          const mode = action === 'qr' ? 'qr' : (settings.ocr === 'fast' ? 'fast' : 'accurate');
          await request('recognize', { id, mode });
          tell(action === 'qr' ? '已复制二维码内容' : '已复制图片文字');
        } else if (action === 'pin' || action === 'share') {
          await request(action, { id });
        } else if (action === 'copy' || action === 'paste' || action.startsWith('paste-')) {
          const format = action.split('-')[1] || (action === 'copy' ? 'original' : 'auto');
          if (action === 'copy') {
            await request('copy', { id, format });
            if (panel) return await request('dismissPanel');
            tell('已复制到剪贴板');
          } else await request('paste', { id, format, targetPid: destination });
        }
        await refresh();
      }
    } catch (err) {
      tell(err.message || String(err));
    } finally {
      busy = false;
      if (visible()) controls();
    }
  }

  function onKey(event) {
    if (!visible() || event.defaultPrevented) return;
    if (event.target.closest?.('dialog.clip-prefs')) return;
    const mod = event.metaKey || event.ctrlKey;
    if (document.querySelector('dialog[open]')) {
      if (mod && event.key.toLowerCase() === 'k' && container.querySelector('dialog[open]')) event.stopPropagation();
      return;
    }
    if (!container.contains(event.target) && event.target !== document.body) return;
    const selectedText = search.selectionStart !== search.selectionEnd && event.target === search;
    const action = keyAction(event, selectedText || !window.getSelection()?.isCollapsed);
    if (!action || (action === 'primary' && event.target.closest('button'))) return;
    if (action === 'escape' && !search.value && kind === 'all') {
      if (!panel) return;
      event.preventDefault();
      event.stopPropagation();
      if (!event.repeat) execute('closePanel');
      return;
    }
    if (!total) return;
    event.preventDefault();
    event.stopPropagation();
    if (action === 'escape') return resetSearch();
    if (busy || !ready || !total) return;
    if (action === 'up' || action === 'down') {
      const index = items.indexOf(selected) + (action === 'down' ? 1 : -1);
      if (items[index]) select(items[index]);
    } else if (!event.repeat && (selected || ['clear', 'filter', 'actions'].includes(action))) {
      execute(action);
    }
  }

  shell.onclick = event => {
    const button = event.target.closest('button');
    if (button && !button.disabled) return execute(button.dataset.action);
    const row = event.target.closest('[data-index]');
    if (row && ready && !busy) select(items[Number(row.dataset.index)]);
  };
  list.ondblclick = event => {
    if (event.target.closest('[data-index]') && ready && !busy) execute('primary');
  };
  search.oninput = searchNow;
  const update = () => { if (visible()) refresh(); };
  function opened() {
    if (!alive || !container.isConnected || container.querySelector('dialog[open]')) return;
    dismissed = false;
    focusSearch = true;
    search.value = '';
    kind = 'all';
    resetSelection();
    refresh();
  }
  function closed() {
    dismissed = true;
    routeChanged();
  }
  function routeChanged() {
    if (visible()) {
      update();
      return;
    }
    revision++;
    clearTimeout(timer);
    // The window can be reused. Clear decrypted content and invalidate pending requests.
    target = '';
    targetPid = 0;
    error('');
    find('.clip-access').hidden = true;
    emptyState('正在载入剪贴板历史', '');
    items = [];
    total = 0;
    search.value = '';
    kind = 'all';
    ready = false;
    focusSearch = true;
    list.replaceChildren();
    select(null);
    for (const dialog of container.querySelectorAll('dialog[open]')) dialog.close();
  }
  document.addEventListener('keydown', onKey, true);
  window.addEventListener('hashchange', routeChanged);
  window.addEventListener('clipboard-open', opened);
  window.addEventListener('clipboard-closed', closed);
  window.addEventListener('focus', update);
  document.addEventListener('visibilitychange', update);
  const events = window.__TAURI__?.event;
  if (events?.listen) {
    events.listen('devkit://clipboard-changed', update).then(stop => {
      if (alive) unsubscribe = stop;
      else stop();
    }).catch(() => tell('无法自动刷新，切回窗口可重新加载。'));
  }
  refresh();
  return () => {
    alive = false;
    routeChanged();
    unsubscribe?.();
    window.removeEventListener('hashchange', routeChanged);
    window.removeEventListener('clipboard-open', opened);
    window.removeEventListener('clipboard-closed', closed);
    window.removeEventListener('focus', update);
    document.removeEventListener('visibilitychange', update);
    document.removeEventListener('keydown', onKey, true);
  };
}

export default {
  id: 'clipboard', title: '剪贴板历史', subtitle: '搜索复制过的文本、图片和文件，粘贴到前一个应用。',
  icon: 'clipboard', order: 110, group: '效率工具', mount,
  openWindow: invoke && /Mac/.test(navigator.platform) ? () => request('openPanel') : null,
  async deactivate() {
    if (invoke) await request('deactivate');
  }
};
