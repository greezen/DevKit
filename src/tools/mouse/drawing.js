const directions = [
  ['↑', 0, -100], ['↗', 100, -100], ['→', 100, 0], ['↘', 100, 100],
  ['↓', 0, 100], ['↙', -100, 100], ['←', -100, 0], ['↖', -100, -100]
];

// Single continuous strokes. Retrace connecting segments without lifting the button.
const letters = {
  A: [[0,10],[4,0],[8,10],[6,5],[2,5]],
  B: [[0,10],[0,0],[5,0],[7,1],[7,3],[5,5],[0,5],[6,5],[8,7],[8,9],[6,10],[0,10]],
  C: [[8,1],[5,0],[2,1],[0,4],[0,6],[2,9],[5,10],[8,9]],
  D: [[0,10],[0,0],[4,0],[7,2],[8,5],[7,8],[4,10],[0,10]],
  E: [[8,0],[0,0],[0,5],[6,5],[0,5],[0,10],[8,10]],
  F: [[8,0],[0,0],[0,10],[0,5],[6,5]],
  G: [[8,1],[5,0],[2,1],[0,4],[0,6],[2,9],[5,10],[8,9],[8,6],[5,6]],
  H: [[0,0],[0,10],[0,5],[8,5],[8,0],[8,10]],
  I: [[0,0],[6,0],[3,0],[3,10],[0,10],[6,10]],
  J: [[7,0],[7,7],[6,9],[3,10],[1,9],[0,6]],
  K: [[0,0],[0,10],[0,6],[7,0],[2,4],[8,10]],
  L: [[0,0],[0,100],[100,100]], // Same trigger as ↓→.
  M: [[0,10],[0,0],[5,6],[10,0],[10,10]],
  N: [[0,10],[0,0],[8,10],[8,0]],
  O: [[4,0],[1,1],[0,5],[1,9],[4,10],[7,9],[8,5],[7,1],[4,0]],
  P: [[0,10],[0,0],[5,0],[7,1],[7,4],[5,5],[0,5]],
  Q: [[4,0],[1,1],[0,5],[1,9],[4,10],[7,9],[8,5],[7,1],[4,0],[9,11]],
  R: [[0,10],[0,0],[5,0],[7,1],[7,4],[5,5],[0,5],[3,5],[8,10]],
  S: [[8,1],[5,0],[1,1],[0,3],[2,5],[6,5],[8,7],[7,9],[3,10],[0,9]],
  T: [[0,0],[8,0],[4,0],[4,10]],
  U: [[0,0],[0,7],[1,9],[3,10],[7,10],[9,9],[10,7],[10,0]],
  V: [[0,0],[4,10],[8,0]],
  W: [[0,0],[2,10],[5,4],[8,10],[10,0]],
  X: [[0,0],[8,10],[4,5],[8,0],[0,10]],
  Y: [[0,0],[4,5],[8,0],[4,5],[4,10]],
  Z: [[0,0],[8,0],[0,10],[8,10]]
};

export const gesturePaths = [
  directions.map(([name, x, y]) => [name, [[0, 0], [x, y]]]),
  directions.flatMap(([first, x, y]) => directions
    .filter(([second]) => second !== first)
    .map(([second, dx, dy]) => [first + second, [[0, 0], [x, y], [x + dx, y + dy]]])),
  Object.entries(letters)
];

export function recording(points) {
  if (!points.some(([x, y]) => Math.hypot(x - points[0][0], y - points[0][1]) >= 8)) {
    throw new Error('轨迹太短，请重新绘制。');
  }
  if (points.length <= 128) return points;
  return Array.from({ length: 128 }, (_, i) => points[Math.round(i * (points.length - 1) / 127)]);
}

const svg = name => document.createElementNS('http://www.w3.org/2000/svg', name);

export function pathIcon(path) {
  const image = svg('svg');
  image.setAttribute('width', 24);
  image.setAttribute('height', 24);
  image.setAttribute('aria-label', '手势轨迹，红点为起点');
  image.classList.add('mouse-trajectory');
  image.setAttribute('viewBox', '0 0 24 24');
  if (!path.length) return image;

  const xs = path.map(([x]) => x);
  const ys = path.map(([, y]) => y);
  const width = Math.max(...xs) - Math.min(...xs);
  const height = Math.max(...ys) - Math.min(...ys);
  const scale = 18 / Math.max(width, height, 1);
  const cx = Math.min(...xs) + width / 2;
  const cy = Math.min(...ys) + height / 2;
  const points = path.map(([x, y]) => [12 + (x - cx) * scale, 12 + (y - cy) * scale]);
  const line = svg('polyline');
  line.setAttribute('points', points.join(' '));
  const start = svg('circle');
  start.setAttribute('cx', points[0][0]);
  start.setAttribute('cy', points[0][1]);
  start.setAttribute('r', 2);
  image.append(line, start);
  return image;
}

function listenForDrawing(board, save, message) {
  let pointer;
  let points;
  const line = svg('polyline');
  board.append(line);
  function add(event) {
    const { left, top, width, height } = board.getBoundingClientRect();
    const x = Math.round(Math.max(0, Math.min(width, event.clientX - left)));
    const y = Math.round(Math.max(0, Math.min(height, event.clientY - top)));
    const last = points.at(-1);
    if (last && Math.hypot(last[0] - x, last[1] - y) < 2) return;
    if (points.length >= 1024) {
      points = points.filter((_, index) => index % 2 === 0);
      line.setAttribute('points', points.join(' '));
    }
    points.push([x, y]);
    const point = board.createSVGPoint();
    point.x = x;
    point.y = y;
    line.points.appendItem(point);
  }
  board.onpointerdown = event => {
    if (event.button !== 0 || pointer !== undefined) return;
    board.setPointerCapture(event.pointerId);
    pointer = event.pointerId;
    points = [];
    line.points.clear();
    save([]);
    message.textContent = '';
    add(event);
  };
  board.onpointermove = event => {
    if (pointer === event.pointerId) add(event);
  };
  board.onpointerup = event => {
    if (pointer !== event.pointerId) return;
    pointer = undefined;
    add(event);
    try {
      save(recording(points));
    } catch (error) {
      message.textContent = error.message;
    }
  };
  board.onlostpointercapture = () => { pointer = undefined; };
}

export function renderDrawing(host, path = []) {
  host.innerHTML = `
    <div class="mouse-drawing">
      <div class="mouse-row"><div data-categories></div><span class="mouse-muted">红点为起点</span></div>
      <div data-choices></div>
      <div data-preview></div>
      <div class="mouse-muted" data-tip role="status"></div>
    </div>`;
  const tabs = host.querySelector('[data-categories]');
  const choices = host.querySelector('[data-choices]');
  const preview = host.querySelector('[data-preview]');
  const tip = host.querySelector('[data-tip]');
  const categories = ['一个笔画', '二个笔画', '字母', '自定义'];
  let category = path.length ? gesturePaths.findIndex(group =>
    group.some(([, item]) => JSON.stringify(item) === JSON.stringify(path))) : 0;
  if (category < 0) category = 3;
  const selection = { [category]: path };

  function select(item) {
    selection[category] = item;
    preview.replaceChildren();
    if (item.length) preview.append(pathIcon(item));
    else preview.textContent = category === 3 ? '待绘制' : '待选择';
    for (const [index, button] of Array.from(choices.querySelectorAll('button')).entries()) {
      const [, candidate] = gesturePaths[category][index];
      button.setAttribute('aria-pressed', JSON.stringify(candidate) === JSON.stringify(item));
    }
  }
  function show(index) {
    category = index;
    choices.replaceChildren();
    Array.from(tabs.children).forEach((tab, i) => tab.setAttribute('aria-pressed', i === index));
    tip.textContent = ['选择拖动方向。', '按顺序连续拖动两段。', '按住按键一笔写完，交叉处可沿原线折返。', '在网格内按住左键绘制，重新拖动可重画。'][index];
    if (index === 3) {
      const board = svg('svg');
      board.setAttribute('aria-label', '自定义手势绘图区');
      choices.append(board);
      listenForDrawing(board, select, tip);
    } else {
      for (const [name, item] of gesturePaths[index]) {
        const button = document.createElement('button');
        button.type = 'button';
        button.title = name;
        button.setAttribute('aria-label', name);
        button.append(pathIcon(item), name);
        button.onclick = () => select(item);
        choices.append(button);
      }
    }
    select(selection[index] ?? []);
    choices.querySelector('[aria-pressed="true"]')?.scrollIntoView({ block: 'nearest' });
  }

  categories.forEach((title, index) => {
    const button = document.createElement('button');
    button.type = 'button';
    button.textContent = title;
    button.onclick = () => show(index);
    tabs.append(button);
  });
  show(category);
  return () => {
    if (!selection[category]?.length) throw new Error('请先选择或绘制手势轨迹。');
    return selection[category];
  };
}
