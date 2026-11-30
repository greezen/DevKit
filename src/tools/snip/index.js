import { icon } from '../../icons.js';
import { imagePoint, selectionBetween, selectedPng } from './crop.js';
import './style.css';

function mount(container) {
  const invoke = window.__TAURI__?.core.invoke;
  container.innerHTML = `
    <section class="snip-tool">
      <div class="snip-toolbar">
        <select aria-label="选择显示器" hidden></select>
        <button type="button" class="primary-button" data-action="capture">${icon('scan', 15)}开始截图</button>
        <button type="button" class="light-button" data-action="paste">${icon('clipboard', 15)}粘贴图片</button>
        <button type="button" class="light-button" data-action="open">${icon('file', 15)}打开图片</button>
        <input type="file" accept="image/png,image/jpeg,image/webp" hidden>
      </div>
      <div class="snip-card">
        <header class="snip-head"><strong>图片预览</strong><span data-size></span></header>
        <div class="snip-stage">
          <div class="snip-empty">${icon('scan', 34)}<strong>等待图片</strong><span>截图或打开图片后，拖动选择需要的区域。</span></div>
          <div class="snip-frame" hidden><img alt="截图预览" draggable="false"><div class="snip-selection" hidden></div></div>
        </div>
        <div class="snip-footer">
          <button type="button" class="primary-button" data-action="copy" disabled>${icon('copy', 15)}复制图片</button>
          <button type="button" class="light-button" data-action="pin" disabled>${icon('panel', 15)}置顶贴图</button>
          <button type="button" class="plain-button" data-action="reset" disabled>重置选区</button>
        </div>
      </div>
      <p class="snip-message" role="status"></p>
    </section>`;

  const find = selector => container.querySelector(selector);
  const action = name => find(`[data-action="${name}"]`);
  const monitors = find('select');
  const fileInput = find('input');
  const frame = find('.snip-frame');
  const image = find('img');
  const box = find('.snip-selection');
  const message = find('.snip-message');
  let currentUrl = '';
  let selected = null;
  let drag = null;
  let busy = false;
  let disposed = false;
  if (!invoke) {
    action('capture').disabled = true;
    action('capture').title = '请在桌面版截取屏幕';
    action('pin').title = '请在桌面版使用置顶贴图';
    message.textContent = '桌面版支持屏幕截图与置顶贴图。';
  }

  function update() {
    const loaded = Boolean(currentUrl);
    const width = image.naturalWidth;
    const height = image.naturalHeight;
    frame.hidden = !loaded;
    find('.snip-empty').hidden = loaded;
    box.hidden = !selected;
    if (selected) {
      box.style.left = `${100 * selected.x / width}%`;
      box.style.top = `${100 * selected.y / height}%`;
      box.style.width = `${100 * selected.width / width}%`;
      box.style.height = `${100 * selected.height / height}%`;
    }
    find('[data-size]').textContent = !loaded ? '' :
      `${selected ? '选区' : '原图'}  ${selected?.width ?? width} × ${selected?.height ?? height} px`;
    action('capture').disabled = !invoke || busy;
    action('paste').disabled = busy;
    action('open').disabled = busy;
    action('copy').disabled = !loaded || busy || Boolean(drag);
    action('pin').disabled = !invoke || !loaded || busy || Boolean(drag);
    action('reset').disabled = !selected || busy || Boolean(drag);
  }

  async function loadImage(blob) {
    const url = URL.createObjectURL(blob);
    const probe = new Image();
    probe.src = url;
    try {
      await probe.decode();
    } catch {
      URL.revokeObjectURL(url);
      throw new Error('无法解码图片，请选择 PNG、JPEG 或 WebP 文件。');
    }
    if (disposed) {
      URL.revokeObjectURL(url);
      return;
    }
    const previous = currentUrl;
    currentUrl = url;
    selected = null;
    drag = null;
    image.src = url;
    await image.decode();
    if (previous) URL.revokeObjectURL(previous);
    message.textContent = '拖动图片选择区域，或直接使用整张图片。';
  }

  async function perform(work) {
    if (busy || disposed) return;
    busy = true;
    update();
    message.classList.remove('snip-error');
    try {
      await work();
    } catch (err) {
      if (!disposed) {
        message.textContent = err?.message || String(err);
        message.classList.add('snip-error');
      }
    } finally {
      busy = false;
      if (!disposed) update();
    }
  }

  if (invoke) {
    perform(async () => {
      const displays = await invoke('list_monitors');
      for (const display of displays) {
        monitors.add(new Option(display.name, String(display.id), display.primary, display.primary));
      }
      monitors.hidden = displays.length < 2;
    });
  }

  action('capture').onclick = () => perform(async () => {
    const id = monitors.value === '' ? null : Number(monitors.value);
    const bytes = await invoke('capture_screen', { id });
    await loadImage(new Blob([new Uint8Array(bytes)], { type: 'image/png' }));
  });
  action('open').onclick = () => fileInput.click();
  fileInput.onchange = () => {
    const file = fileInput.files[0];
    fileInput.value = '';
    if (file) perform(() => loadImage(file));
  };
  action('paste').onclick = () => perform(async () => {
    if (invoke) {
      const bytes = await invoke('read_image');
      await loadImage(new Blob([new Uint8Array(bytes)], { type: 'image/png' }));
      return;
    }
    if (!navigator.clipboard?.read) throw new Error('请使用系统粘贴快捷键或打开图片。');
    for (const item of await navigator.clipboard.read()) {
      const type = item.types.find(value => value.startsWith('image/'));
      if (type) return loadImage(await item.getType(type));
    }
    throw new Error('剪贴板中没有图片。');
  });
  container.addEventListener('paste', pasteFile);
  function pasteFile(event) {
    const file = Array.from(event.clipboardData?.files || []).find(value => value.type.startsWith('image/'));
    if (file) {
      event.preventDefault();
      perform(() => loadImage(file));
    }
  }

  const point = event => imagePoint(event.clientX, event.clientY, image.getBoundingClientRect(), image.naturalWidth, image.naturalHeight);
  frame.onpointerdown = event => {
    if (event.button !== 0 || busy || drag) return;
    drag = { id: event.pointerId, start: point(event), initial: selected };
    frame.setPointerCapture(event.pointerId);
    selected = null;
    update();
  };
  frame.onpointermove = event => {
    if (drag?.id !== event.pointerId) return;
    selected = selectionBetween(drag.start, point(event));
    update();
  };
  frame.onpointerup = event => {
    if (drag?.id !== event.pointerId) return;
    selected = selectionBetween(drag.start, point(event));
    if (!selected.width || !selected.height) selected = null;
    drag = null;
    update();
  };
  frame.onpointercancel = () => {
    if (drag) selected = drag.initial;
    drag = null;
    update();
  };
  action('reset').onclick = () => { selected = null; update(); };
  action('copy').onclick = () => perform(async () => {
    const png = selectedPng(image, selected);
    if (invoke) {
      await invoke('copy_png', await (await png).arrayBuffer());
    } else if (navigator.clipboard?.write && typeof ClipboardItem === 'function') {
      await navigator.clipboard.write([new ClipboardItem({ 'image/png': png })]);
    } else {
      await png;
      throw new Error('此浏览器无法复制图片，请使用桌面版。');
    }
    message.textContent = '图片已复制到剪贴板。';
  });
  action('pin').onclick = () => perform(async () => {
    const png = await selectedPng(image, selected);
    await invoke('pin_png', await png.arrayBuffer());
    message.textContent = '已创建置顶贴图。拖动贴图可移动，按 Esc 可关闭。';
  });

  return () => {
    disposed = true;
    container.removeEventListener('paste', pasteFile);
    if (currentUrl) URL.revokeObjectURL(currentUrl);
  };
}

export default {
  id: 'snip', title: '截图贴图', subtitle: '截取屏幕区域，复制图片或将它置顶在桌面。', icon: 'scan',
  order: 80, group: '图像', mount,
};
