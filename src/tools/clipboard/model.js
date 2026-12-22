export const types = {
  all: '全部类型', pinned: '已置顶', text: '文本', image: '图片', file: '文件', link: '链接', email: '邮箱', color: '颜色'
};
export const formats = { original: '原始格式', plain: '纯文本', html: 'HTML', rtf: 'RTF', png: 'PNG' };

export function colorCode(value) {
  const color = value.trim();
  return /^(?:#(?:[a-f\d]{3,4}|[a-f\d]{6}|[a-f\d]{8})|(?:rgb|hsl)a?\([\d.,% /+-]+\))$/i.test(color) ? color : '';
}

export function entryTitle(item) {
  if (item.name) return item.name;
  if (item.kind === 'image') {
    if (item.count > 1) return item.count + ' 张图片';
    return item.width && item.height ? '图片 · ' + item.width + ' × ' + item.height : '图片';
  }
  if (item.kind === 'file') {
    const first = item.text.split('\n', 1)[0].split('/').pop() || item.text;
    return item.count > 1 ? first + ' 等 ' + item.count + ' 个文件' : first;
  }
  return item.text.trim().replace(/\s+/g, ' ') || '空白文本';
}

export function byteSize(bytes) {
  if (bytes < 1024) return bytes + ' B';
  if (bytes < 1024 ** 2) return (bytes / 1024).toFixed(1) + ' KB';
  return (bytes / 1024 ** 2).toFixed(1) + ' MB';
}

export function relativeTime(ms, now = Date.now()) {
  const elapsed = now - ms;
  if (elapsed < 60000) return '刚刚';
  if (elapsed < 3600000) return Math.floor(elapsed / 60000) + ' 分钟前';
  if (elapsed < 86400000) return Math.floor(elapsed / 3600000) + ' 小时前';
  return new Date(ms).toLocaleDateString('zh-CN', { month: 'short', day: 'numeric' });
}

// A search with a text selection still owns the usual Cut shortcut.
export function keyAction(event, hasSelection) {
  if (event.isComposing || event.keyCode === 229 || event.altKey) return;
  const key = event.key.toLowerCase();
  if (event.metaKey || event.ctrlKey) {
    if (event.shiftKey) return key === 'x' ? 'clear' : undefined;
    if (key === 'x' && hasSelection) return;
    return { enter: 'copy', k: 'actions', p: 'filter', e: 'rename', '.': 'pin', x: 'delete' }[key];
  }
  if (event.shiftKey) return;
  return { enter: 'primary', arrowup: 'up', arrowdown: 'down', escape: 'escape' }[key];
}

export function actions(item, settings, target, key) {
  const list = [];
  const add = (id, label, shortcut = '') => list.push({ id, label, shortcut });
  if (item) {
    const pasteTo = target ? '粘贴到 ' + target : '粘贴到前一个应用';
    add('paste', pasteTo, settings.primary === 'paste' ? '↵' : '');
    add('copy', '复制到剪贴板', key + ' ↵');
    for (const format of item.formats) {
      if (Object.hasOwn(formats, format)) add('paste-' + format, '粘贴为' + formats[format]);
    }
    add('pin', item.pinned ? '取消置顶' : '置顶', key + ' .');
    add('rename', '重命名', key + ' E');
    if (item.kind === 'image') {
      add('ocr', '识别并复制图片文字');
      add('qr', '识别并复制二维码内容');
    } else if (item.kind !== 'file') {
      add('edit', '编辑内容');
      add('snippet', '保存为全局短语');
    }
    add('share', '分享…');
    add('delete', '删除这条记录…', key + ' X');
  }
  add('filter', '按类型筛选', key + ' P');
  add('next', '顺序粘贴下一条');
  add('reset', '重置粘贴顺序');
  add('clear', '批量删除…', '⇧ ' + key + ' X');
  add('settings', '剪贴板设置');
  return list;
}
