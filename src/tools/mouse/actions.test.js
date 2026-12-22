import test from 'node:test';
import assert from 'node:assert/strict';
import { actionLabel, normalizeArgument, recordedShortcut, presetGroups } from './actions.js';

test('records physical keys and the same modifier mask as the mouse tap', () => {
  const left = recordedShortcut({ code: 'ArrowLeft', metaKey: true });
  assert.deepEqual(left, { kind: 'shortcut', key: 123, modifiers: 8, value: '←', label: '快捷键 ⌘←' });
  const all = recordedShortcut({
    code: 'KeyA', key: 'å', metaKey: true, shiftKey: true, altKey: true, ctrlKey: true,
    getModifierState: key => key === 'Fn'
  });
  assert.equal(all.key, 0);
  assert.equal(all.modifiers, 31);
  assert.equal(recordedShortcut({ code: 'ShiftLeft' }), null);
  assert.equal(recordedShortcut({ code: 'Unidentified' }), null);
  assert.notEqual(recordedShortcut({ code: 'Digit1' }).key, recordedShortcut({ code: 'Numpad1' }).key);
});

test('preset identifiers are unique and screenshot entries resolve to actual actions', () => {
  const ids = Object.values(presetGroups).flatMap(group => Object.keys(group));
  assert.equal(new Set(ids).size, ids.length);
  assert.equal(actionLabel({ kind: 'preset', value: 'closeWindow' }), '关闭窗口');
  assert.equal(actionLabel({ kind: 'preset', value: 'pageBottom' }), '网页到底');
  assert.equal(actionLabel({ kind: 'simulate', value: 'desktop' }), '桌面/调度中心');
  assert.equal(actionLabel({ kind: 'shortcut', key: 125, modifiers: 1 }), '快捷键 ⌃↓');
});

test('HUD and table labels never reveal script source, path or input text', () => {
  for (const action of [
    { kind: 'script', value: 'private' },
    { kind: 'preset', value: 'text', argument: 'private' },
    { kind: 'preset', value: 'open', argument: '/private' }
  ]) assert.ok(!actionLabel(action).includes('private'));
});

test('custom window accepts screen-relative offsets, rejects malformed or zero-size frames', () => {
  assert.equal(normalizeArgument('customWindow', '0， 02， 800， 600'), '0,2,800,600');
  for (const bad of ['0,0,0,100', '20,0,800', '-1,0,10,10', '0,0,1e2,12', '0,0,32768,2']) {
    assert.throws(() => normalizeArgument('customWindow', bad));
  }
});

test('open targets must be absolute paths or http(s) URLs, input text retains whitespace', () => {
  assert.equal(normalizeArgument('text', ' a '), ' a ');
  assert.equal(normalizeArgument('open', ' ~/Documents '), '~/Documents');
  assert.equal(normalizeArgument('open', 'https://example.com/示例'), 'https://example.com/%E7%A4%BA%E4%BE%8B');
  for (const bad of ['javascript: alert()', 'file:///foo', 'relative', 'https://?', '', null]) {
    assert.throws(() => normalizeArgument('open', bad));
  }
});
