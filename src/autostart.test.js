import test from 'node:test';
import assert from 'node:assert/strict';
import { setImmediate as settle } from 'node:timers/promises';
import { initAutostart } from './autostart.js';

test('登录项只在用户操作时修改，写入失败后恢复实际状态', async t => {
  const previous = globalThis.window;
  globalThis.window = new EventTarget();
  t.after(() => {
    if (previous === undefined) delete globalThis.window;
    else globalThis.window = previous;
  });

  const input = new EventTarget();
  const writes = [];
  const notices = [];
  let enabled = false;
  let denied = false;
  const service = {
    isEnabled: async () => enabled,
    enable: async () => {
      writes.push(true);
      if (denied) throw new Error('拒绝');
      enabled = true;
    },
    disable: async () => { writes.push(false); enabled = false; }
  };
  initAutostart(input, service, text => notices.push(text));
  await settle();
  assert.equal(input.checked, false);
  assert.deepEqual(writes, []);

  const toggle = async value => {
    input.checked = value;
    input.dispatchEvent(new Event('change'));
    assert.equal(input.disabled, true);
    await settle();
    assert.equal(input.disabled, false);
  };
  await toggle(true);
  assert.equal(input.checked, true);
  await toggle(false);
  assert.equal(input.checked, false);
  denied = true;
  await toggle(true);
  assert.equal(input.checked, false);
  assert.match(notices.at(-1), /拒绝/);

  enabled = true;
  window.dispatchEvent(new Event('focus'));
  await settle();
  assert.equal(input.checked, true);
  assert.deepEqual(writes, [true, false, true]);
});
