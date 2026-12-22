import { test } from 'node:test';
import assert from 'node:assert/strict';
import { defaults } from './defaults.js';

test('右键下划再右划只发送关闭标签页动作，直线下划仍然到页底', () => {
  const { rules } = defaults();
  const close = rules.find(rule => rule.id === 'close');
  assert.equal(close.button, 1);
  assert.deepEqual(close.path, [[0, 0], [0, 100], [100, 100]]);
  assert.equal(close.action.kind, 'preset');
  assert.equal(close.action.value, 'closeTab');
  assert.equal(close.note || close.action.label, '关闭标签页');
  assert.equal(rules.find(rule => rule.id === 'bottom').action.value, 'pageBottom');
});

test('mouse starts without interception and resets to the ten reference rules', () => {
  const config = defaults();
  assert.equal(config.enabled, false);
  assert.equal(config.rules.length, 10);
  assert.equal(config.rules.filter(r => r.enabled).length, 9);
  assert.equal(config.rules.at(-1).trigger, 'simulate');
  assert.equal(config.rules.at(-1).enabled, false);
  assert.equal(new Set(config.rules.map(r => r.id)).size, 10);
  assert.deepEqual(config.rules.filter(r => r.cursor).map(r => r.id), ['forward','back','expose','mission','bottom','desktop']);
  config.rules[0].path.length = 0;
  assert.equal(defaults().rules[0].path.length, 3);
});

test('预置手势提示跟随实际动作，不会把滚到页底提示成关闭窗口', () => {
  const { rules } = defaults();
  const hints = Object.fromEntries(rules.map(rule => [rule.id, rule.note || rule.action.label]));
  assert.equal(hints.bottom, '网页到底');
  assert.equal(hints.top, '⌘↑');
  assert.equal(hints.expose, '⌃↓');
  assert.equal(hints.mission, '⌃↑');
  assert.equal(hints.forward, '⌘←');
  assert.equal(hints.back, '⌘→');
});
