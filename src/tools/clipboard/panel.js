import '../../style.css';
import { initTheme } from '../../theme.js';
import { icon } from '../../icons.js';
import { notify } from '../../notify.js';
import { readIds, saveIds } from '../../storage.js';
import clipboard from './index.js';
import './panel.css';

initTheme();
const root = document.querySelector('#panel-root');
clipboard.mount(root, { icon, primaryKey: '⌘', notify, panel: true });

const favorite = root.querySelector('[data-action="favorite"]');
function updateFavorite() {
  const active = readIds('favorites').has(clipboard.id);
  favorite.setAttribute('aria-pressed', String(active));
  favorite.title = active ? '取消收藏剪贴板工具' : '收藏剪贴板工具';
  favorite.setAttribute('aria-label', favorite.title);
}
favorite.onclick = event => {
  event.stopPropagation();
  const ids = readIds('favorites');
  if (!ids.delete(clipboard.id)) ids.add(clipboard.id);
  saveIds('favorites', ids);
  updateFavorite();
};
updateFavorite();

for (const type of ['dragover', 'drop']) {
  window.addEventListener(type, event => event.preventDefault());
}
const events = window.__TAURI__?.event;
if (events) {
  events.listen('devkit://clipboard-open', () => {
    updateFavorite();
    window.dispatchEvent(new Event('clipboard-open'));
  }).catch(() => notify('无法监听剪贴板快捷键'));
  events.listen('devkit://clipboard-closed', () => {
    document.querySelector('#toast').hidden = true;
    window.dispatchEvent(new Event('clipboard-closed'));
  }).catch(() => notify('无法监听窗口关闭'));
  events.listen('devkit://clipboard-notice', event => {
    if (!document.hidden) notify(event.payload);
  }).catch(() => {});
}
