import test from 'node:test';
import assert from 'node:assert/strict';
import { previewStore } from './store.js';

function library() {
  const data = new Map();
  return previewStore({ getItem: key => data.get(key) ?? null, setItem: (key, value) => data.set(key, value) });
}
const initial = { id: 'one', name: '签名', trigger: ':sig', body: '开发部\n', kind: 'text', enabled: true };

test('preview library keeps exact text and prevents ambiguous enabled prefixes', () => {
  const store = library();
  store.save(initial);
  assert.equal(store.render(initial.id), '开发部\n');
  const longer = { ...initial, id: 'two', trigger: ':signature' };
  assert.throws(() => store.save(longer), /前缀/);
  store.save({ ...longer, enabled: false });
  assert.throws(() => store.render('two'), /启用/);
  assert.throws(() => store.save({ ...initial, id: 'three', enabled: false }), /已被使用/);
  store.save({ ...initial, trigger: ':SIG' });
  assert.equal(store.list().length, 2);
  store.remove('one');
  assert.deepEqual(store.list().map(row => row.id), ['two']);
});

test('browser preview stores scripts as data and refuses to run them', () => {
  const store = library();
  for (const kind of ['python', 'javascript', 'shell', 'powershell']) {
    store.save({ ...initial, kind });
    assert.throws(() => store.render(initial.id), /桌面版/);
  }
  for (const trigger of ['date', ':', ':👋', ':' + 'a'.repeat(33)]) {
    assert.throws(() => store.save({ ...initial, trigger }), /缩写/);
  }
  assert.throws(() => store.save({ ...initial, body: '中'.repeat(90000) }), /256 KiB/);
  assert.equal(store.list()[0].kind, 'powershell');
});

test('mixed-width triggers share one spelling and preserve case and body', () => {
  const store = library();
  const body = '：ＳiＧ－１＿２';
  assert.equal(store.save({ ...initial, trigger: body, body }).trigger, ':SiG-1_2');
  assert.equal(store.render(initial.id), body);
  assert.throws(() => store.save({ ...initial, id: '2', trigger: ':ＳiG-１_2' }), /已被使用/);
  assert.throws(() => store.save({ ...initial, id: '2', trigger: '：ＳiＧ' }), /前缀/);
  store.save({ ...initial, id: '3', trigger: ':sig' });
  for (const token of ['：Ⓐ', '：K', '：①', '：ﬂ', '：中']) {
    assert.throws(() => store.save({ ...initial, trigger: token }), /缩写/);
  }
});

test('preview preserves a complete PHP CLI file without running it', () => {
  const store = library();
  const snippet = { ...initial, kind: 'php', body: '<?php\necho "你好 PHP", PHP_EOL;\n' };
  store.save(snippet);
  assert.deepEqual(store.list(), [snippet]);
  assert.throws(() => store.render(snippet.id), /桌面版/);
});
