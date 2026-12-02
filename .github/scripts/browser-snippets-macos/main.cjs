const {app, BrowserWindow, session} = require('electron');
const assert = require('node:assert/strict');
const path = require('node:path');

const temp = process.env.DEVKIT_BROWSER_TEST_DIR;
assert.ok(temp, 'Use run.py with a fresh temporary profile');
for (const key of ['userData','sessionData','crashDumps']) app.setPath(key,temp);
app.setActivationPolicy('prohibited');
for (const flag of ['disable-background-networking','disable-component-update','disable-sync'])
  app.commandLine.appendSwitch(flag);
const sleep = ms => new Promise(resolve => setTimeout(resolve,ms));

async function check() {
  await app.whenReady();
  const privateSession = session.fromPartition('devkit-browser-fixture');
  privateSession.webRequest.onBeforeRequest((d,cb)=>cb({cancel:!d.url.startsWith('file:')}));
  const win = new BrowserWindow({show:false,focusable:false,skipTaskbar:true,width:640,height:400,
    webPreferences:{session:privateSession, backgroundThrottling:false, sandbox:true, nodeIntegration:false}});
  const wc = win.webContents;
  await wc.loadFile(path.join(__dirname,'form.html'));
  wc.debugger.attach();
  await wc.debugger.sendCommand('Emulation.setFocusEmulationEnabled',{enabled:true});
  app.setAccessibilitySupportEnabled(true);
  const native = require(path.join(temp,'native.node')).call;
  const bundle = native('initialize','');
  assert.ok(bundle, 'expected a real application bundle');
  console.log('Hidden Chromium',process.versions.chrome,'Electron',process.versions.electron,'bundle',bundle);
  async function dom(name,...args) {
    return wc.executeJavaScript(name+'('+args.map(x=>JSON.stringify(x)).join(',')+')');
  }
  async function poll(read, done, timeout = 2000) {
    const deadline = Date.now() + timeout;
    let value;
    do {
      value = await read();
      if (done(value)) break;
      await sleep(15);
    } while (Date.now() < deadline);
    return value;
  }
  async function expose(id) {
    assert.equal(await dom('focused'), id);
    const ready = await poll(() => native('focus', id), result => result === 'ready');
    assert.equal(ready, 'ready', 'Chromium AX did not publish ' + id);
  }

  const longText = '跨应用开发者工具箱验证'.repeat(20) + '\n' + '👩🏽‍💻🚀🙂'.repeat(8);
  assert.ok([...longText].length > 200);
  const failures = [];
  const cases = [
    {id:'plain', body:'1111'},
    {id:'plain', body:'１１１１', trigger:'：ｔｔｔ', description:'fullwidth trigger and verbatim output'},
    {id:'multiline', body:'宽度匹配', trigger:'：tｔt', description:'mixed-width trigger'},
    {id:'controlled', body:'已提交', trigger:'：ｔｔｔ', observed:':ttt', description:'ASCII keys commit fullwidth text'},
    {id:'plain', trigger:'：ｔＴｔ', observed:':ttt', mismatch:true, description:'input method changed letter case'},
    {id:'unclassified', body:'无标识符'},
    {id:'controlled', body:'可控🌍'},
    {id:'controlled', body:'\n可控🌍\r\n结\r尾', singleLineText:'可控🌍结尾', description:'strip CR/LF without submitting form'},
    {id:'multiline', body:'第一行🙂\n第二行'},
    {id:'multiline', body:'\t缩进\n\t第二行', description:'leading tab without moving focus'},
    {id:'multiline', body:'\n\n换行\n', description:'leading, consecutive and trailing newlines'},
    {id:'multiline', body:longText, description:'long text and consecutive emoji'},
    {id:'rich', body:'1234567890123456789🙂末尾'},
    {id:'rich', body:'分段🙂\n下一行'},
    {id:'plainrich', body:'正文📗\n下一段', description:'unroled contenteditable'},
    {id:'rich', body:'\n'.repeat(25) + '书签', description:'25 consecutive line breaks in rich text'},
    {id:'plain', body:'שלום 🌙 مرحباً', rtl:true, description:'RTL single-line caret'},
    {id:'multiline', body:'שלום 🌙\nمرحباً', rtl:true, description:'RTL multiline caret'},
    {id:'secret', guarded:true},
    {id:'readonly', guarded:true, inert:true},
    {id:'readonly', guarded:true, inert:true, prefix:':ttt', description:'preexisting matching suffix'},
    {id:'button', guarded:true, inert:true},
    {id:'page', guarded:true, inert:true},
    {id:'plain', moved:true}
  ];
  const stats = () => JSON.parse(native('stats', ''));
  for (const {id, body='invalid expansion', guarded, inert, moved, description, prefix, singleLineText, rtl, trigger=':ttt', observed, mismatch} of cases) {
    const before = prefix || (rtl ? 'לפני ' : '头🌙 ');
    const after = rtl ? ' אחרי' : ' 尾';
    await dom('prepare', id, before, after, rtl ? 'rtl' : 'ltr');
    await expose(id);
    native('reset', '');
    const original = await dom('snapshot', id);
    const board = stats().board;
    let count = 0;
    for (const key of trigger) {
      native(observed ? 'imeKey' : 'key', (observed || trigger)[count] + key);
      ++count;
      const eventType = observed ? 'input' : 'keyup';
      const typed = await poll(() => dom('snapshot', id),
        state => state.events.filter(event => event.type === eventType).length >= count);
      const events = typed.events.filter(event => event.type === eventType);
      assert.equal(events.length, count, 'missing ' + eventType + ' in ' + id);
      const last = events.at(-1);
      assert.ok(last.trusted && last.target === id && last.active === id, 'input did not reach ' + id);
    }
    const typed = await dom('snapshot', id);
    assert.equal(typed.text, inert ? original.text : before + trigger + after, 'typed trigger in ' + id);
    if (moved) {
      await dom('prepare', 'multiline', '目标', '');
      await expose('multiline');
    }
    // A hidden renderer exports its AX cache on the Cocoa event loop. Our in-process
    // queries would starve this loop if they blocked waiting for an out-of-process update.
    if ((!guarded && !moved) || prefix) {
      const synchronized = await poll(() => native('readyRange', trigger), result => result === 'synced');
      assert.equal(synchronized, 'synced', 'Chromium has not published the typed suffix in ' + id);
    }
    const route = native('expand', body);
    const inserted = singleLineText ?? body;
    const expected = guarded || moved || mismatch ? typed.text : before + inserted + after;
    const seen = await poll(async () => {
      if (id === 'controlled') await dom('renderControlled');
      return dom('snapshot', id);
    }, state => state.text === expected);
    const signals = stats();
    const edits = seen.events.slice(typed.events.length);
    const checks = [];
    if (seen.text !== expected) checks.push('DOM value');
    if (seen.focused !== (moved ? 'multiline' : id)) checks.push('active field');
    if (seen.events.some(event => event.type === 'submit')) checks.push('form submitted');
    if (board !== signals.board || edits.some(event => event.type === 'paste' || event.inputType === 'insertFromPaste')) checks.push('clipboard');
    if (id === 'controlled' && seen.model !== expected) checks.push('controlled model');
    if (!guarded && !moved && !mismatch) {
      for (const type of ['beforeinput', 'input']) {
        const events = edits.filter(event => event.type === type);
        const insertsText = events.some(event => event.inputType?.startsWith('insert'));
        if (!insertsText || events.some(e => !e.trusted || e.active !== id || e.target !== id))
          checks.push('trusted insertion ' + type);
      }
      if (seen.caret !== before.length + inserted.length) checks.push('caret');
      if (!route.startsWith('rc=0') || signals.posted < 2 || signals.rendered !== 1) checks.push('native writer');
    } else {
      if (guarded && signals.matched) checks.push('matched protected control');
      if (signals.posted || signals.rendered) checks.push('entered rule rendering or posted keys');
      if (edits.some(e => e.type === 'input' || e.type === 'beforeinput')) checks.push('unexpected edit');
      if (moved && (await dom('snapshot', 'multiline')).text !== '目标') checks.push('focus destination changed');
    }
    const label = [id, description, moved ? 'after focus switch' : null].filter(Boolean).join(' ');
    console.log(label, route, checks.length ? 'FAIL ' + checks.join(', ') : 'PASS');
    if (checks.length) {
      failures.push(label + ': ' + checks.join(', '));
      if (seen.text !== expected) {
        const actualPoints = [...seen.text];
        const expectedPoints = [...expected];
        const mismatch = expectedPoints.findIndex((c, i) => c !== actualPoints[i]);
        console.log('First differences at code point', mismatch,
          JSON.stringify({expected:expectedPoints.slice(mismatch,mismatch+25).join(''),
                          actual:actualPoints.slice(mismatch,mismatch+25).join(''),
                          units:seen.text.length, expectedUnits:expected.length, caret:seen.caret}));
      }
    }
  }
  assert.equal(win.isVisible(),false);
  assert.equal(win.isFocused(),false);
  native('finish','');
  win.destroy();
  assert.deepEqual(failures,[]);
}
check().then(()=>app.exit(0)).catch(error=>{console.error(error.message);app.exit(1);});
