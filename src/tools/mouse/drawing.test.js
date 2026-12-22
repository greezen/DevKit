import assert from 'node:assert/strict';
import test from 'node:test';
import { gesturePaths, recording } from './drawing.js';
import { defaults } from './defaults.js';

test('单笔八方向、双笔转折和字母均提供可存储的连续轨迹', () => {
  assert.equal(gesturePaths[0].length, 8);
  assert.equal(gesturePaths[1].length, 8 * 7);
  assert.equal(gesturePaths[2].map(([name]) => name).join(''), 'ABCDEFGHIJKLMNOPQRSTUVWXYZ');
  for (const [, path] of gesturePaths.flat()) {
    assert.ok(path.length >= 2 && path.length <= 128);
    for (const point of path) {
      assert.equal(point.length, 2);
      assert.ok(point.every(Number.isFinite));
    }
  }
});

test('截图中的绘图规则可从预设列表重新选取，L 与下再右是同一轨迹', () => {
  const presets = new Map(gesturePaths.flat());
  const encoded = new Set([...presets.values()].map(path => JSON.stringify(path)));
  assert.equal(encoded.size, presets.size - 1);
  assert.deepEqual(presets.get('L'), presets.get('↓→'));
  for (const rule of defaults().rules.filter(item => item.trigger === 'draw')) {
    assert.ok(encoded.has(JSON.stringify(rule.path)));
  }
});

test('自绘忽略点击和轻微抖动，长轨迹压缩后保留首尾', () => {
  assert.throws(() => recording([[15, 10]]));
  assert.throws(() => recording([[15, 10], [17, 12], [16, 12]]));
  const points = Array.from({ length: 721 }, (_, x) => [x, x * 2]);
  const path = recording(points);
  assert.equal(path.length, 128);
  assert.deepEqual(path[0], points[0]);
  assert.deepEqual(path.at(-1), points.at(-1));
  assert.deepEqual(recording([[0, 0], [30, 100], [0, 0]]), [[0, 0], [30, 100], [0, 0]]);
});
