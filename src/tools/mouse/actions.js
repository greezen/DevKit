import { modifierNames } from './defaults.js';

export const presetGroups = {
  '窗口控制': {
    closeWindow: '关闭窗口', minimize: '窗口最小化', zoomWindow: '窗口缩放', maximize: '窗口最大化',
    fullscreen: '进入或退出全屏', enterFullscreen: '进入全屏', exitFullscreen: '退出全屏',
    nextWindow: '下一个窗口', previousWindow: '上一个窗口', centerWindow: '窗口居中',
    maxWidth: '宽度最大化', maxHeight: '高度最大化', restoreWindow: '恢复窗口位置和大小',
    previousScreen: '移到上一个屏幕', nextScreen: '移到下一个屏幕',
    customWindow: '自定义窗口位置和大小', unminimize: '恢复最小化窗口',
    windowLeftSpace: '拖动窗口到上一桌面', windowRightSpace: '拖动窗口到下一桌面',
    minimizeAll: '最小化当前应用的全部窗口', unminimizeAll: '恢复当前应用的全部窗口'
  },
  '分屏': {
    leftHalf: '左半屏', rightHalf: '右半屏', topHalf: '上半屏', bottomHalf: '下半屏',
    topLeft: '左上四分屏', topRight: '右上四分屏', bottomLeft: '左下四分屏', bottomRight: '右下四分屏'
  },
  '浏览器': {
    back: '网页后退', forward: '网页前进', pageTop: '网页到顶', pageBottom: '网页到底',
    pageUp: '向上翻页', pageDown: '向下翻页', reload: '刷新', newTab: '新建标签页',
    closeTab: '关闭标签页', reopenTab: '重新打开关闭的标签页', previousTab: '上一个标签页',
    nextTab: '下一个标签页', zoomIn: '放大', zoomOut: '缩小', actualSize: '实际大小'
  },
  '系统与应用': {
    missionControl: '调度中心', appWindows: '应用程序窗口', desktop: '显示桌面',
    previousSpace: '上一个桌面', nextSpace: '下一个桌面', switchApp: '反向切换应用程序',
    previousApp: '上一个应用', hideApp: '隐藏当前应用', hideOthers: '隐藏其他应用', quitApp: '退出当前应用',
    settings: '打开当前应用设置', menuItem: '点击菜单项', spotlight: '聚焦搜索',
    launchpad: '打开启动台', systemSettings: '打开系统设置', dock: '显示或隐藏程序坞',
    emoji: '插入表情', inputSource: '切换输入法', screenshot: '截取选区', captureTools: '截屏工具栏',
    lockScreen: '锁定屏幕', forceQuit: '打开强制退出窗口', screenSaver: '启动屏幕保护',
    darkMode: '切换为深色模式', lightMode: '切换为浅色模式', toggleMode: '切换深浅外观',
    controlCenter: '控制中心', notificationCenter: '通知中心', privacy: '隐私与安全性设置'
  },
  '访达与打开': {
    open: '打开应用、网址、文件或文件夹', finder: '打开访达', home: '用户文件夹',
    documents: '文稿文件夹', downloads: '下载文件夹', applications: '应用程序文件夹',
    finderWindow: '新建访达窗口', rootFolder: '启动磁盘根目录', desktopFolder: '桌面文件夹',
    utilities: '实用工具文件夹', computer: '电脑', iCloud: 'iCloud 云盘', network: '网络',
    airDrop: '隔空投送', recents: '最近使用', getInfo: '显示所选项目简介',
    newFolder: '新建文件夹', enclosingFolder: '返回上一层目录', openSelection: '打开所选项目',
    showHidden: '切换隐藏文件可见性', goToFolder: '前往文件夹', quickLook: '快速查看'
  },
  '鼠标和文本': {
    leftClick: '左键点击', rightClick: '右键点击', middleClick: '中键点击',
    cmdClick: '⌘ + 点按', shiftClick: '⇧ + 点按', cmdShiftClick: '⇧⌘ + 点按', cmdOptionClick: '⌥⌘ + 点按',
    text: '输入文本', copy: '复制', cut: '剪切', paste: '粘贴', selectAll: '全选',
    undo: '撤销', redo: '重做', delete: '退格', find: '查找', save: '保存'
  },
  '声音与亮度': {
    play: '播放或暂停', nextTrack: '下一曲', previousTrack: '上一曲',
    volumeUp: '调高音量', volumeDown: '调低音量', mute: '静音',
    brightnessUp: '调高亮度', brightnessDown: '调低亮度', fineBrightnessUp: '小幅调高亮度',
    fineBrightnessDown: '小幅调低亮度', externalBrightnessUp: '调高外接屏幕亮度',
    externalBrightnessDown: '调低外接屏幕亮度', keyboardUp: '调高键盘背光', keyboardDown: '调低键盘背光',
    fineVolumeUp: '小幅调高音量', fineVolumeDown: '小幅调低音量'
  }
};
const presets = Object.assign({}, ...Object.values(presetGroups));
export const argumentsFor = {
  open: '输入 https:// 或 http:// 网址，或以 / 或 ~/ 开头的本机路径。',
  menuItem: '请输入前台应用菜单项的完整标题，包括省略号。',
  customWindow: '依次输入左侧距离、顶部距离、宽度、高度，例如 20,40,980,640。相对当前屏幕可用区域，单位为点。',
  text: '请输入要插入的文本。'
};

export function normalizeArgument(id, argument) {
  if (!Object.hasOwn(argumentsFor, id)) return '';
  const value = typeof argument === 'string' && id !== 'text' ? argument.trim() : argument;
  if (typeof value !== 'string' || !value || value.includes('\0') || value.length > 4096) throw new Error(argumentsFor[id]);
  if (id === 'customWindow') {
    const numbers = value.replaceAll('，', ',').split(',').map(part => part.trim());
    if (numbers.length !== 4 || numbers.some((n, i) => !/^\d{1,5}$/.test(n) || Number(n) > 32767 || (i >= 2 && !Number(n)))) {
      throw new Error(argumentsFor[id]);
    }
    return numbers.map(Number).join(',');
  }
  if (id === 'open' && !/^~?\//.test(value)) {
    if (!/^https?:\/\/\S+$/i.test(value)) throw new Error(argumentsFor.open);
    try {
      const normalized = new URL(value).href;
      if (normalized.length <= 4096) return normalized;
    } catch { /* The editor and import validator share a localized error. */ }
    throw new Error(argumentsFor.open);
  }
  return value;
}

export const simulations = {
  desktop: ['桌面/调度中心', '左右切换桌面，上移显示调度中心，下移显示应用窗口。请启用系统的调度中心快捷键。'],
  scroll: ['自由滚动', '按住并向任意方向拖动来滚动内容。'],
  zoomRotate: ['缩放/旋转', '上下移动缩放，左右移动旋转。仅适用于支持对应触控板手势的应用。'],
  smartZoom: ['智能缩放', '松开时模拟双指轻点两次，需应用支持智能缩放。'],
  navigate: ['后退/前进', '向左后退，向右前进。']
};

function actionHint(kind, id) {
  if (kind === 'simulate') return simulations[id]?.[1] || '';
  if (kind === 'script') return '仅运行你信任的脚本。手势触发后会在本机执行，超时 15 秒。';
  if (kind !== 'preset') return '';
  if (id === 'closeTab') return '访达使用「文件」菜单关闭当前标签页，其他应用发送 ⌘W。只剩一页时，应用可能关闭窗口。';
  if (id === 'closeWindow') return '点击窗口的红色关闭按钮，可能同时关闭该窗口内的所有标签页。';
  if (id === 'windowLeftSpace' || id === 'windowRightSpace') {
    return '请绑定侧键或中键。按住左键拖动标题栏时触发，需开启系统的切换空间快捷键。';
  }
  if (id.endsWith('Mode')) return '首次切换系统外观时，请允许自动化控制「系统事件」。';
  if (Object.hasOwn(presetGroups['声音与亮度'], id)) return '调节效果取决于系统、键盘和显示器支持。';
  return argumentsFor[id] || '';
}

// KeyboardEvent.code is physical, independent of the current keyboard layout. Values are
// virtual key codes from HIToolbox/Events.h, not the browser's legacy keyCode.
const keys = {
  ArrowLeft: 123, ArrowRight: 124, ArrowUp: 126, ArrowDown: 125, Enter: 36, Space: 49, Tab: 48,
  Escape: 53, Backspace: 51, Delete: 117, Home: 115, End: 119, PageUp: 116, PageDown: 121,
  Minus: 27, Equal: 24, BracketLeft: 33, BracketRight: 30, Backslash: 42, Semicolon: 41, Quote: 39,
  Comma: 43, Period: 47, Slash: 44, Backquote: 50, IntlBackslash: 10, IntlYen: 93, IntlRo: 94,
  NumpadEnter: 76, NumpadDecimal: 65, NumpadMultiply: 67, NumpadAdd: 69, NumpadDivide: 75,
  NumpadSubtract: 78, NumpadEqual: 81, NumpadComma: 95, NumLock: 71, ContextMenu: 110
};
const labels = {
  ArrowLeft: '←', ArrowRight: '→', ArrowUp: '↑', ArrowDown: '↓', Enter: '↩', Space: '空格', Tab: '⇥',
  Escape: 'Esc', Backspace: '⌫', Delete: '⌦', Minus: '-', Equal: '=', BracketLeft: '[', BracketRight: ']',
  Backslash: '\\', Semicolon: ';', Quote: "'", Comma: ',', Period: '.', Slash: '/', Backquote: '`'
};
[0,11,8,2,14,3,5,4,34,38,40,37,46,45,31,35,12,15,1,17,32,9,13,7,16,6]
  .forEach((key, i) => { keys['Key' + String.fromCharCode(65 + i)] = key; });
[29,18,19,20,21,23,22,26,28,25].forEach((key, i) => { keys['Digit' + i] = key; });
[82,83,84,85,86,87,88,89,91,92].forEach((key, i) => { keys['Numpad' + i] = key; });
[122,120,99,118,96,97,98,100,101,109,103,111,105,107,113,106,64,79,80,90]
  .forEach((key, i) => { keys['F' + (i + 1)] = key; });
const keyNames = new Map(Object.entries(keys).map(([code, key]) => [key, labels[code] || code.replace(/^(Key|Digit)/, '')]));

export function actionLabel({ kind, value, key, modifiers: mask }) {
  if (kind === 'script') return 'AppleScript';
  if (kind === 'simulate') return simulations[value]?.[0] || '模拟触控板';
  if (kind === 'shortcut') {
    const prefix = modifierNames.filter((_, i) => mask & (1 << i)).join('');
    return '快捷键 ' + prefix + (keyNames.get(key) || value || '');
  }
  return Object.hasOwn(presets, value) ? presets[value] : '未知动作';
}

function withLabel(kind, value, key = 0, mask = 0) {
  const action = { kind, key, modifiers: mask, value };
  return { ...action, label: actionLabel(action) };
}

export function recordedShortcut(event) {
  const key = keys[event.code];
  if (!keyNames.has(key)) return null;
  const mask = (event.ctrlKey ? 1 : 0) | (event.altKey ? 2 : 0) | (event.shiftKey ? 4 : 0) |
    (event.metaKey ? 8 : 0) | (event.getModifierState?.('Fn') ? 16 : 0);
  return withLabel('shortcut', keyNames.get(key), key, mask);
}

function shortcutEditor(host, action) {
  host.innerHTML = `
    <input readonly aria-label="录制快捷键" placeholder="点此录制快捷键">
    <div class="mouse-row"><select aria-label="主键"><option value="">选择主键</option></select></div>
    <small class="mouse-muted">若快捷键被系统占用，可在此手动选择主键和修饰键。</small>`;
  const recorder = host.querySelector('input');
  const select = host.querySelector('select');
  for (const [key, name] of keyNames) select.add(new Option(name, key));
  const checks = modifierNames.map((symbol, i) => {
    const label = document.createElement('label');
    const check = document.createElement('input');
    check.type = 'checkbox';
    check.setAttribute('aria-label', ['Control', 'Option', 'Shift', 'Command', 'Fn'][i]);
    label.append(check, symbol);
    select.parentElement.append(label);
    check.onchange = update;
    return check;
  });
  function read() {
    if (!select.value) throw new Error('请录制或选择快捷键。');
    const key = Number(select.value);
    const mask = checks.reduce((bits, check, i) => check.checked ? bits | (1 << i) : bits, 0);
    return withLabel('shortcut', keyNames.get(key), key, mask);
  }
  function update() {
    recorder.value = select.value ? read().label : '';
  }
  function show(shortcut) {
    select.value = shortcut.key;
    checks.forEach((check, i) => { check.checked = Boolean(shortcut.modifiers & (1 << i)); });
    update();
  }
  select.onchange = update;
  recorder.onkeydown = event => {
    if (event.code === 'Tab' && !event.ctrlKey && !event.altKey && !event.metaKey) return;
    event.preventDefault();
    event.stopPropagation();
    const shortcut = recordedShortcut(event);
    if (shortcut) show(shortcut);
  };
  if (action.kind === 'shortcut') show(action);
  return read;
}

export function renderAction(host, current, simulate) {
  const action = current || {};
  host.innerHTML = `
    <div class="mouse-row"><label>执行动作 <select aria-label="动作类型"></select></label>
      <select aria-label="选择动作"></select></div>
    <div class="mouse-stack" data-options></div>
    <div class="mouse-stack" data-shortcut></div>
    <small class="mouse-muted"></small>`;
  const [kind, choice] = host.querySelectorAll('select');
  const hint = host.lastElementChild;
  const options = host.querySelector('[data-options]');
  const recorder = host.querySelector('[data-shortcut]');
  const shortcut = shortcutEditor(recorder, action);
  const script = document.createElement('textarea');
  script.rows = 5;
  script.placeholder = '输入 AppleScript，例如 display notification "完成"';
  script.setAttribute('aria-label', 'AppleScript');
  script.spellcheck = false;
  if (action.kind === 'script') script.value = action.value;
  const args = {};
  for (const [id, placeholder] of Object.entries(argumentsFor)) {
    const input = document.createElement(id === 'text' ? 'textarea' : 'input');
    input.setAttribute('aria-label', presets[id]);
    input.placeholder = placeholder;
    input.maxLength = 4096;
    if (action.value === id) input.value = action.argument || '';
    args[id] = input;
  }
  if (simulate) {
    kind.add(new Option('模拟触控板', 'simulate'));
    for (const [id, [title]] of Object.entries(simulations)) choice.add(new Option(title, id));
  } else {
    kind.add(new Option('预设', 'preset'));
    kind.add(new Option('快捷键', 'shortcut'));
    kind.add(new Option('脚本', 'script'));
    for (const [name, group] of Object.entries(presetGroups)) {
      const list = document.createElement('optgroup');
      list.label = name;
      for (const [id, title] of Object.entries(group)) list.append(new Option(title, id));
      choice.append(list);
    }
  }
  if (simulate === (action.kind === 'simulate') && action.kind) {
    kind.value = action.kind;
    if (simulate || action.kind === 'preset') choice.value = action.value;
  }
  function refresh() {
    choice.hidden = !simulate && kind.value !== 'preset';
    recorder.hidden = kind.value !== 'shortcut';
    const field = kind.value === 'script' ? script : !choice.hidden && args[choice.value];
    options.replaceChildren(...(field ? [field] : []));
    options.hidden = !field;
    hint.textContent = actionHint(kind.value, choice.value);
    hint.hidden = !hint.textContent;
  }
  kind.onchange = choice.onchange = refresh;
  refresh();
  return () => {
    if (kind.value === 'shortcut') return shortcut();
    if (kind.value === 'script') {
      if (!script.value.trim()) throw new Error('请填写 AppleScript。');
      if (new TextEncoder().encode(script.value).length > 65536) throw new Error('脚本不能超过 64 KiB。');
      return withLabel('script', script.value);
    }
    if (!choice.value) throw new Error('请选择要执行的动作。');
    const result = withLabel(kind.value, choice.value);
    if (args[choice.value]) result.argument = normalizeArgument(choice.value, args[choice.value].value);
    return result;
  };
}
