import { initTheme } from '../../theme.js';

initTheme();
const image = document.querySelector('img');
const status = document.querySelector('output');
const pin = window.__TAURI__?.window.getCurrentWindow();
let url;

async function show() {
  try {
    if (!pin) throw new Error('此页面由 DevKit 的置顶贴图功能打开。');
    const bytes = await window.__TAURI__.core.invoke('pin_image');
    url = URL.createObjectURL(new Blob([new Uint8Array(bytes)], { type: 'image/png' }));
    image.src = url;
    await image.decode();
    image.hidden = false;
    status.hidden = true;
  } catch (err) {
    status.textContent = err?.message || String(err);
  }
}
image.addEventListener('mousedown', event => {
  if (event.button === 0) pin.startDragging();
});
document.addEventListener('keydown', event => {
  if (event.key === 'Escape') pin?.close();
});
window.addEventListener('pagehide', () => { if (url) URL.revokeObjectURL(url); });
show();
