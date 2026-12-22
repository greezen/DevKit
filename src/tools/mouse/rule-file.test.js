import assert from 'node:assert/strict';
import test from 'node:test';
import { defaults } from './defaults.js';
import { parseRuleFile } from './rule-file.js';

const file = rules => JSON.stringify({ format: 'devkit.mouse.v1', rules });
const { rules } = defaults();
const draw = rules[0];

test('导入后重新分配应用和 ID，全部停用，过滤无关字段并重建提示', () => {
  const script = { ...draw, id: 'script', extra: 1,
    action: { kind: 'script', value: 'return 42', extra: true, label: '关闭窗口' } };
  const input = file([...rules, script]);
  const result = parseRuleFile('\uFEFF' + input, 'com.apple.finder');
  assert.equal(result.length, rules.length + 1);
  assert.equal(new Set(result.map(rule => rule.id)).size, result.length);
  assert.ok(result.every(rule => !rule.enabled && rule.app === 'com.apple.finder'));
  assert.notEqual(result[0].id, parseRuleFile(input, '')[0].id);
  assert.equal('extra' in result.at(-1), false);
  assert.deepEqual(result.at(-1).action, { kind: 'script', value: 'return 42', key: 0, modifiers: 0, label: 'AppleScript' });
});

test('独立滚轮固定为中键编号，接受四向滚轮和修饰键', () => {
  const scroll = { ...draw, trigger: 'scroll', button: 2, modifiers: 31, path: [] };
  for (const secondary of [0, 1, 2, 3]) {
    assert.equal(parseRuleFile(file([{ ...scroll, secondary }]), '')[0].secondary, secondary);
  }
  for (const patch of [{ button: 1 }, { secondary: 4 }]) {
    assert.throws(() => parseRuleFile(file([{ ...scroll, ...patch }]), ''), /第 1 条/);
  }
});

test('无效的第二条规则使整份文件失败，指出规则序号', () => {
  const patches = [
    { id: draw.id }, { enabled: 1 }, { app: null }, { cursor: 'false' }, { button: 0 },
    { modifiers: 32 }, { button: 1.5 }, { trigger: 'unknown' }, { secondary: 1 },
    { trigger: 'chord', secondary: 1, path: [] }, { trigger: 'wheel', secondary: 4, path: [] },
    { note: '🖱'.repeat(257) }, { note: '\0' }, { path: [[0, 0]] }, { path: [[0, 1], [1, null]] },
    { action: null }, { action: { kind: 'preset', value: 'toString' } },
    { action: { kind: 'preset', value: 'open', argument: 'javascript:alert(1)' } },
    { action: { kind: 'simulate', value: 'desktop' } },
    { action: { kind: 'script', value: '🖱'.repeat(16385) } },
    { action: { kind: 'shortcut', value: 'A', key: 128, modifiers: 0 } }
  ];
  for (const patch of patches) {
    const invalid = { ...draw, id: 'second', ...patch };
    assert.throws(() => parseRuleFile(file([draw, invalid]), ''), /第 2 条/);
  }
});

test('拒绝错误格式、空规则、超过 1024 条或 4 MiB 的文件', () => {
  for (const input of ['', 'null', '[]', '{}', file([]), file([draw]).replace('v1', 'v2')]) {
    assert.throws(() => parseRuleFile(input, ''));
  }
  assert.throws(() => parseRuleFile(file(Array(1025).fill(draw)), ''), /1024/);
  assert.throws(() => parseRuleFile('🖱'.repeat(1024 * 1024 + 1), ''), /4 MiB/);
});

test('按 UTF-8 字节限制脚本和文件，允许达到上限，备注按字符计数', () => {
  const script = { ...draw, note: '🖱'.repeat(256), action: { kind: 'script', value: '🖱'.repeat(16384) } };
  const source = file([script]);
  const padded = source + ' '.repeat(4 * 1024 * 1024 - new TextEncoder().encode(source).length);
  const [imported] = parseRuleFile(padded, '');
  assert.equal(imported.note, script.note);
  assert.equal(imported.action.value, script.action.value);
  assert.throws(() => parseRuleFile(padded + ' ', ''), /4 MiB/);
});
