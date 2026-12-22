import './style.css';
import { tools } from './registry.js';
import { icon } from './icons.js';
import brandIcon from '../src-tauri/icons/128x128.png';
import { readIds, saveIds } from './storage.js';
import { notify } from './notify.js';
import { initAutostart } from './autostart.js';
import { initTheme } from './theme.js';
import { version } from '../package.json';

const primaryKey = /Mac|iPhone|iPad/.test(navigator.platform) ? '⌘' : 'Ctrl';
const disabled = readIds('disabled');
let favorites = readIds('favorites');
const panels = new Map();
const app = document.querySelector('#app');
const mainWindow = window.__TAURI__?.window?.getCurrentWindow();

app.innerHTML = `
  <aside class="sidebar" id="sidebar">
    <div class="brand"><img class="brand-mark" src="${brandIcon}" width="43" height="43" alt=""><span><strong>DevKit</strong><small>开发者工具箱</small></span></div>
    <div class="sidebar-search">${icon('search', 16)}<input id="search" type="search" placeholder="搜索工具…" aria-label="搜索工具"><kbd>${primaryKey} K</kbd></div>
    <nav class="nav-scroll" aria-label="工具导航">
      <div class="nav-heading">工作台</div>
      <a class="nav-link" href="#all" data-page="all">${icon('grid')}<span>全部工具</span></a>
      <a class="nav-link" href="#favorites" data-page="favorites">${icon('star')}<span>我的收藏</span></a>
      <div class="nav-heading tools-heading">工具列表</div>
      <div id="tool-nav"></div>
    </nav>
    <div class="side-bottom"><a class="nav-link" href="#modules" data-page="modules">${icon('sliders')}<span>模块管理</span></a>
    <div class="build-info"><span><i class="status-dot"></i>本地工作区</span><span>v${version}</span></div></div>
  </aside>
  <button id="backdrop" aria-label="关闭侧栏" hidden></button>
  <main class="main-shell">
    <header class="topbar"><button class="icon-button" id="sidebar-toggle" aria-label="切换侧栏" title="切换侧栏">${icon('panel', 19)}</button><i class="bar-divider"></i><span class="crumb-root">工作台</span>${icon('right', 12)}<span id="crumb"></span><span class="local-tag">${icon('shield', 15)}本地处理</span>
      <label class="theme-picker"><span>外观</span><select id="theme-mode" aria-label="外观"><option value="system">随系统</option><option value="light">浅色</option><option value="dark">深色</option></select></label>
    </header>
    <div class="workspace"><div class="inner"><div id="page-head"></div><div id="content"></div></div></div>
    <footer class="statusbar"><span><i class="status-dot"></i>就绪</span><div class="status-actions">
      ${mainWindow ? '<label class="login-start" title="登录后在后台运行，点击托盘菜单可显示主窗口"><input id="autostart" type="checkbox" disabled>登录时自动启动</label>' : ''}
      <button type="button" id="shortcuts">${icon('keyboard', 15)} 快捷键</button>${mainWindow ? '<button type="button" id="quit">退出 DevKit</button>' : ''}</div></footer>
  </main>
  <dialog id="shortcut-dialog"><div class="dialog-heading"><strong>键盘快捷键</strong><button class="icon-button" aria-label="关闭">${icon('close')}</button></div><dl>
    <div><dt>搜索工具</dt><dd><kbd>${primaryKey}</kbd> <kbd>K</kbd></dd></div>
    <div><dt>格式化 JSON</dt><dd><kbd>${primaryKey}</kbd> <kbd>Enter</kbd></dd></div>
    <div><dt>${mainWindow ? '收起弹层或隐藏主窗口' : '关闭弹窗或收起搜索'}</dt><dd><kbd>Esc</kbd></dd></div></dl></dialog>
  <div id="toast" role="status" aria-live="polite" hidden></div>`;

const $ = selector => app.querySelector(selector);
initTheme($('#theme-mode'));
if (mainWindow) initAutostart($('#autostart'), window.__TAURI__.autostart, notify);
const search = $('#search');
const content = $('#content');
const heading = $('#page-head');
const dialog = $('#shortcut-dialog');
const enabledTools = () => tools.filter(tool => !disabled.has(tool.id));
let current = '';
const invoke = window.__TAURI__?.core?.invoke;
async function copy(text) {
  if (invoke) return invoke('copy_text', { text });
  return navigator.clipboard.writeText(text);
}
async function paste() {
  if (invoke) return invoke('read_text');
  return navigator.clipboard.readText();
}

const ctx = { copy, paste, notify, primaryKey, icon };
const toolIcon = (tool, size = 17) => `<span class="tool-icon tone-${tool.id}">${icon(tool.icon, size)}</span>`;

function renderNav() {
  const query = search.value.trim().toLocaleLowerCase();
  const matches = enabledTools().filter(tool => `${tool.id} ${tool.title} ${tool.subtitle}`.toLocaleLowerCase().includes(query));
  const nav = $('#tool-nav');
  nav.replaceChildren();
  for (const tool of matches) {
    const link = document.createElement('a');
    link.className = 'nav-link tool-link';
    link.dataset.page = tool.id;
    link.href = `#${tool.id}`;
    link.innerHTML = `${toolIcon(tool)}<span></span>`;
    link.lastElementChild.textContent = tool.title;
    nav.append(link);
  }
  if (!matches.length) {
    const empty = document.createElement('p');
    empty.className = 'nav-empty';
    empty.textContent = query ? '未找到匹配工具' : '可在模块管理中启用工具';
    nav.append(empty);
  }
  app.querySelectorAll('[data-page]').forEach(link => {
    if (link.dataset.page === current) link.setAttribute('aria-current', 'page');
    else link.removeAttribute('aria-current');
  });
}

function head(title, subtitle, leadingIcon) {
  heading.innerHTML = `<div class="page-heading"><div class="hero-icon">${leadingIcon}</div><div><h1></h1><p></p></div></div>`;
  heading.querySelector('h1').textContent = title;
  heading.querySelector('p').textContent = subtitle;
  $('#crumb').textContent = title;
  document.title = `${title} · DevKit`;
}

function favoriteButton(id) {
  const button = document.createElement('button');
  button.className = 'light-button favorite';
  const update = () => {
    const active = favorites.has(id);
    button.innerHTML = icon('star', 16) + (active ? '已收藏' : '收藏');
    button.setAttribute('aria-pressed', String(active));
  };
  update();
  button.onclick = () => {
    if (favorites.has(id)) favorites.delete(id);
    else favorites.add(id);
    saveIds('favorites', favorites);
    update();
  };
  return button;
}

function mountTool(tool) {
  head(tool.title, tool.subtitle, icon(tool.icon, 27));
  heading.append(favoriteButton(tool.id));
  let panel = panels.get(tool.id);
  if (!panel) {
    const element = document.createElement('section');
    element.className = 'tool-workspace';
    content.append(element);
    const cleanup = tool.mount(element, ctx);
    panel = { element, cleanup };
    panels.set(tool.id, panel);
  } else {
    content.append(panel.element);
  }
}

function collection(page) {
  const manage = page === 'modules';
  const isFavorites = page === 'favorites';
  const list = manage ? tools : enabledTools().filter(tool => !isFavorites || favorites.has(tool.id));
  const title = manage ? '模块管理' : isFavorites ? '我的收藏' : '全部工具';
  const description = manage ? '选择侧栏中可用的工具。停用模块会清除该模块当前的输入。'
    : isFavorites ? '在工具页面点击收藏，即可在这里快速打开。' : '选择一个工具，开始本地处理。';
  head(title, description, icon(manage ? 'sliders' : isFavorites ? 'star' : 'grid', 26));
  const grid = document.createElement('div');
  grid.className = 'collection-grid';
  for (const tool of list) {
    const card = document.createElement(manage ? 'label' : 'a');
    card.className = 'tool-card';
    if (!manage) card.href = `#${tool.id}`;
    card.innerHTML = `${toolIcon(tool, 23)}<div><strong></strong><p></p></div>`;
    card.querySelector('strong').textContent = tool.title;
    card.querySelector('p').textContent = tool.subtitle;
    if (manage) {
      const toggle = document.createElement('input');
      toggle.type = 'checkbox';
      toggle.checked = !disabled.has(tool.id);
      toggle.setAttribute('aria-label', `启用${tool.title}`);
      toggle.onchange = async () => {
        if (!toggle.checked && tool.deactivate) {
          toggle.disabled = true;
          try {
            await tool.deactivate();
          } catch (error) {
            toggle.checked = true;
            notify(error?.message || String(error));
            return;
          } finally {
            toggle.disabled = false;
          }
        }
        if (toggle.checked) disabled.delete(tool.id);
        else {
          disabled.add(tool.id);
          panels.get(tool.id)?.cleanup?.();
          panels.delete(tool.id);
        }
        saveIds('disabled', disabled);
        renderNav();
      };
      card.append(toggle);
    }
    grid.append(card);
  }
  if (!list.length) {
    const empty = document.createElement('div');
    empty.className = 'empty-state';
    empty.innerHTML = icon(isFavorites ? 'star' : 'package', 30);
    const label = document.createElement('p');
    label.textContent = isFavorites ? '还没有收藏的已启用工具' : '尚未启用工具';
    const action = document.createElement('a');
    action.className = 'light-button';
    action.href = isFavorites ? '#all' : '#modules';
    action.textContent = isFavorites ? '浏览工具' : '管理模块';
    empty.append(label, action);
    grid.append(empty);
  }
  content.append(grid);
}

function closeDrawer() {
  app.classList.remove('drawer-open');
  $('#backdrop').hidden = true;
}
function openWindow(tool) {
  closeDrawer();
  tool.openWindow().catch(error => notify(error?.message || String(error)));
}

app.addEventListener('click', event => {
  const link = event.target.closest('a[href^="#"]');
  if (!link) return;
  const tool = enabledTools().find(item => item.id === link.hash.slice(1));
  if (!tool?.openWindow) return;
  event.preventDefault();
  openWindow(tool);
});

function showRoute() {
  const requested = location.hash.slice(1);
  const tool = enabledTools().find(item => item.id === (requested || 'json'));
  if (tool?.openWindow) {
    history.replaceState(history.state, '', '#' + (current || 'all'));
    openWindow(tool);
    if (!current) showRoute();
    return;
  }
  current = tool?.id || (['all', 'favorites', 'modules'].includes(requested) ? requested : 'all');
  closeDrawer();
  content.replaceChildren();
  if (tool) mountTool(tool);
  else collection(current);
  renderNav();
  $('.tool-link[aria-current="page"]')?.scrollIntoView({ block: 'nearest' });
  $('.workspace').scrollTop = 0;
}

function openSearch() {
  app.classList.remove('sidebar-hidden');
  if (matchMedia('(max-width: 800px)').matches) {
    app.classList.add('drawer-open');
    $('#backdrop').hidden = false;
  }
  search.focus();
  search.select();
}

$('#sidebar-toggle').onclick = () => {
  if (matchMedia('(max-width: 800px)').matches) {
    app.classList.add('drawer-open');
    $('#backdrop').hidden = false;
  } else {
    app.classList.toggle('sidebar-hidden');
  }
};
$('#backdrop').onclick = closeDrawer;
$('#sidebar').addEventListener('click', event => { if (event.target.closest('a')) closeDrawer(); });
search.oninput = renderNav;
search.onkeydown = event => {
  if (event.key === 'Enter') {
    const first = $('#tool-nav a');
    if (first) {
      search.value = '';
      renderNav();
      const tool = enabledTools().find(item => item.id === first.dataset.page);
      if (tool?.openWindow) openWindow(tool);
      else location.hash = first.hash;
      search.blur();
      closeDrawer();
    }
  }
};
$('#shortcuts').onclick = () => dialog.showModal();
if (mainWindow) $('#quit').onclick = () => window.__TAURI__.app.exit(0).catch(error => notify(String(error)));
dialog.querySelector('button').onclick = () => dialog.close();
document.addEventListener('keydown', event => {
  if (!event.defaultPrevented && (event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'k') {
    event.preventDefault();
    openSearch();
  }
  if (event.key === 'Escape') {
    if (event.defaultPrevented || event.repeat || event.isComposing || event.keyCode === 229 ||
        event.ctrlKey || event.metaKey || event.altKey || event.shiftKey || document.querySelector('dialog[open]')) return;
    const searching = document.activeElement === search;
    if (searching) {
      search.value = '';
      renderNav();
      search.blur();
    }
    if (searching || app.classList.contains('drawer-open')) {
      event.preventDefault();
      closeDrawer();
    } else if (mainWindow) {
      event.preventDefault();
      mainWindow.hide().catch(error => notify(String(error)));
    }
  }
  if (event.key === 'Enter' && (event.ctrlKey || event.metaKey) && current === 'json' && !dialog.open) {
    event.preventDefault();
    content.querySelector('[data-format]')?.click();
  }
});
// The mouse rule file drop target handles its own imports. Elsewhere a
// dropped file must not navigate the main WebView away from DevKit.
for (const type of ['dragover', 'drop']) {
  window.addEventListener(type, event => {
    if (event.dataTransfer?.types.includes('Files')) event.preventDefault();
  });
}
window.addEventListener('hashchange', showRoute);
showRoute();

window.addEventListener('storage', event => {
  if (event.key !== 'devkit.favorites') return;
  favorites = readIds('favorites');
  if (current === 'favorites') showRoute();
});

window.__TAURI__?.event?.listen('devkit://clipboard-notice', event => notify(event.payload)).catch(() => {});
