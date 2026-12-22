import assert from 'node:assert/strict';
import test from 'node:test';
import { defaults } from './defaults.js';
import { copyRules, reorderRules, ruleConflict } from './rules.js';

const { rules } = defaults();
const draw = rules[0];

test('预置手势互不冲突，同一应用不能同时启用重复轨迹或模拟触摸板', () => {
  for (const rule of rules) assert.equal(ruleConflict(rule, rules), undefined);
  const repeat = { ...draw, id: 'copy' };
  assert.match(ruleConflict(repeat, rules), /已有/);
  assert.equal(ruleConflict({ ...repeat, enabled: false }, rules), undefined);
  assert.equal(ruleConflict({ ...repeat, app: 'com.apple.finder' }, rules), undefined);
  assert.equal(ruleConflict({ ...repeat, modifiers: 2 }, rules), undefined);
  const simulate = { ...rules.find(rule => rule.trigger === 'simulate'), enabled: true };
  assert.match(ruleConflict(simulate, rules), /模拟触摸板/);
  assert.match(ruleConflict(draw, [simulate]), /模拟触摸板/);
});

test('左键作为主键必须搭配修饰键，组合时可用作次键', () => {
  assert.match(ruleConflict({ ...draw, button: 0 }, []), /修饰键/);
  assert.equal(ruleConflict({ ...draw, button: 0, modifiers: 1 }, []), undefined);
  for (const trigger of ['chord', 'wheel']) {
    const combo = { ...draw, id: 'combo', trigger, secondary: 0, path: [] };
    assert.equal(ruleConflict(combo, rules), undefined);
    assert.equal(ruleConflict({ ...combo, id: 'second', secondary: 2 }, [combo]), undefined);
    assert.match(ruleConflict({ ...combo, id: 'second' }, [combo]), /已有/);
  }
});

test('按下和松开允许配对，同按键的其他手势需先停用', () => {
  const down = { ...draw, id: 'down', trigger: 'down', path: [] };
  const up = { ...down, id: 'up', trigger: 'up' };
  assert.equal(ruleConflict(up, [down]), undefined);
  assert.match(ruleConflict(up, rules), /按下与松开/);
  assert.match(ruleConflict(draw, [down]), /按下与松开/);
  assert.equal(ruleConflict(draw, [{ ...down, enabled: false }]), undefined);
});

test('独立滚轮与中键按下及组合滚轮各自匹配，按方向和修饰键区分', () => {
  const scroll = { ...draw, id: 'free', button: 2, trigger: 'scroll', path: [] };
  const down = { ...scroll, id: 'middle-down', trigger: 'down' };
  const chord = { ...scroll, id: 'wheel', trigger: 'wheel' };
  const repeat = { ...scroll, id: 'copy' };
  assert.equal(ruleConflict(scroll, [down, chord]), undefined);
  assert.equal(ruleConflict({ ...repeat, secondary: 3 }, [scroll]), undefined);
  assert.equal(ruleConflict({ ...repeat, modifiers: 4 }, [scroll]), undefined);
  assert.match(ruleConflict(repeat, [scroll]), /已有/);
});

test('拖动多条规则时保持原顺序，其他应用的规则位置不变', () => {
  const outside = { ...draw, id: 'outside', app: 'com.apple.finder' };
  const items = [rules[0], outside, rules[1], rules[2], rules[3]];
  const selected = new Set([rules[2].id, rules[0].id]);
  assert.deepEqual(reorderRules(items, '', selected, 4), [rules[1], outside, rules[3], rules[0], rules[2]]);
  assert.deepEqual(reorderRules(items, '', selected, 0), [rules[0], outside, rules[2], rules[1], rules[3]]);
});

test('拖到其他应用复制手势，只停用冲突的副本，保留原规则', () => {
  const app = 'com.apple.finder';
  const existing = { ...draw, id: 'outside', app };
  const copied = copyRules([...rules, existing], rules.slice(0, 2), app);
  assert.equal(copied.conflicts, 1);
  assert.deepEqual(copied.rules.slice(-2).map(item => item.enabled), [false, true]);
  assert.equal(copied.rules.at(-1).app, app);
  assert.equal(draw.enabled, true);
  assert.equal(new Set(copied.rules.map(item => item.id)).size, copied.rules.length);
});
