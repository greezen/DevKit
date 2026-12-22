export const toolName = '鼠标手势';
export const buttons = ['左键', '右键', '中键', '四键', '五键', '六键', '七键', '八键'];
export const modifierNames = ['⌃', '⌥', '⇧', '⌘', 'fn'];

export function defaults() {
  const preset = (value, label) => ({ kind: 'preset', value, key: 0, modifiers: 0, label });
  const shortcut = (modifiers, key, value) => ({
    kind: 'shortcut', modifiers, key, value, label: (modifiers === 8 ? '⌘' : '⌃') + value
  });
  const make = (id, button, path, action, cursor) => ({
    id, app: '', enabled: true, button, modifiers: 0, trigger: 'draw', secondary: 0, path, action, cursor, note: ''
  });
  const left = [[0, 0], [-100, 0]];
  const right = [[0, 0], [100, 0]];
  // Leave custom notes empty so the overlay shows the configured action.
  const rules = [
    make('close', 1, [[0, 0], [0, 100], [100, 100]], preset('closeTab', '关闭标签页'), false),
    make('forward', 2, left, shortcut(8, 123, '←'), true),
    make('back', 2, right, shortcut(8, 124, '→'), true),
    make('expose', 1, [[0, 0], [100, 100]], shortcut(1, 125, '↓'), true),
    make('mission', 1, [[0, 0], [-100, 100]], shortcut(1, 126, '↑'), true),
    make('bottom', 1, [[0, 0], [0, 100]], preset('pageBottom', '网页到底'), true),
    make('top', 1, [[0, 0], [0, -100]], shortcut(8, 126, '↑'), false),
    make('previous', 1, right, shortcut(1, 123, '←'), false),
    make('next', 1, left, shortcut(1, 124, '→'), false),
    { ...make('desktop', 1, [], { kind: 'simulate', value: 'desktop', key: 0, modifiers: 0, label: '桌面/调度中心' }, true),
      trigger: 'simulate', enabled: false }
  ];
  return {
    enabled: false, apps: [{ id: 'com.apple.finder', name: '访达' }], rules, blocked: [], mappings: [], lockedDevice: '',
    tracking: { enabled: false, speed: 1, linear: false },
    wheel: { smooth: false, speed: 5, reverseX: false, reverseY: false, apps: [] },
    drawing: { threshold: 8, width: 3, color: '#329dff', showTrail: true, showHint: true, onlyAssigned: true, hintDuration: 0.5 }
  };
}
