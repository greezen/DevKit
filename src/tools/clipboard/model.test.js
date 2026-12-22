import assert from 'node:assert/strict';
import { test } from 'node:test';
import { entryTitle, colorCode, actions, keyAction, byteSize, relativeTime } from './model.js';

test('clipboard labels show groups, preserve custom names, and collapse whitespace only in the list', () => {
  const entry = { text: '  first\n\nsecond  ', kind: 'text' };
  assert.equal(entryTitle(entry), 'first second');
  assert.equal(entry.text, '  first\n\nsecond  ');
  assert.equal(entryTitle({ kind: 'file', text: '/tmp/one.txt\n/tmp/two.png', count: 2 }), 'one.txt 等 2 个文件');
  assert.equal(entryTitle({ kind: 'image', width: 72, height: 96 }), '图片 · 72 × 96');
  assert.equal(entryTitle({ ...entry, name: '常用命令' }), '常用命令');
  assert.equal(byteSize(1536), '1.5 KB');
  assert.equal(relativeTime(0, 3600000), '1 小时前');
});

test('color previews accept only numeric color syntax', () => {
  for (const color of ['#f00', '#1234', '#abcD12', '#ffffff80', 'rgb(80 20 30 / 50%)', 'hsl(12,90%,40%)']) {
    assert.equal(colorCode(' ' + color), color);
  }
  for (const bad of ['', '#12345', '#1234567', 'red', 'url(https://example.com)', '#fff; color:red', 'rgb(var(--x))']) {
    assert.equal(colorCode(bad), '');
  }
});

test('type-specific operations preserve valid original formats and exclude editing binary contents', () => {
  const build = entry => actions(entry, { primary: 'paste' }, '访达', '⌘').map(a => a.id);
  const image = build({ kind: 'image', formats: ['original', 'png', 'unknown'] });
  assert.ok(image.includes('ocr') && image.includes('qr') && image.includes('paste-png'));
  assert.ok(!image.includes('snippet') && !image.includes('edit') && !image.includes('paste-unknown'));
  const text = build({ kind: 'text', formats: ['original', 'plain', 'html'] });
  assert.ok(text.includes('snippet') && text.includes('edit') && text.includes('paste-html'));
  assert.ok(!text.includes('ocr') && !text.includes('paste-png'));
  assert.ok(!build(null).includes('delete'));
});

test('clipboard shortcuts respect text selection, IME and bulk deletion', () => {
  const mod = (key, event = {}, selected = false) => keyAction({ key, metaKey: true, ...event }, selected);
  assert.equal(mod('x', {}, true), undefined);
  assert.equal(mod('x'), 'delete');
  assert.equal(mod('X', { shiftKey: true }), 'clear');
  assert.equal(mod('p'), 'filter');
  assert.equal(mod('k'), 'actions');
  assert.equal(mod('Enter'), 'copy');
  assert.equal(keyAction({ key: 'Enter' }), 'primary');
  assert.equal(keyAction({ key: 'Enter', isComposing: true }), undefined);
  assert.equal(mod('e', { keyCode: 229 }), undefined);
});
