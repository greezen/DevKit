import { buttons, defaults, modifierNames, toolName } from './defaults.js';
import { actionLabel, renderAction } from './actions.js';
import { pathIcon, renderDrawing } from './drawing.js';
import { maxRuleBytes, maxRules, parseRuleFile } from './rule-file.js';

const triggers = {
  draw: '绘图', click: '点击', hold: '按住一秒', chord: '组合按键', wheel: '组合滚轮',
  scroll: '滚轮（无需按键）', simulate: '模拟触摸板', down: '按下', up: '松开'
};
const wheels = ['滚轮向上', '滚轮向下', '滚轮向左', '滚轮向右'];
const allApps = { id: '', name: '所有应用程序' };
const cursorInfo = '执行动作前先激活手势起点处的窗口';

function gestureLabel({ trigger, button, secondary }) {
  const key = buttons[button];
  switch (trigger) {
    case 'draw': return '按住' + key;
    case 'chord': return '按住' + key + ' + ' + buttons[secondary];
    case 'wheel': return '按住' + key + ' + ' + wheels[secondary];
    case 'scroll': return wheels[secondary];
    case 'simulate': return '按住' + key + '模拟触摸板';
    case 'down': case 'up': return triggers[trigger] + key;
    default: return key + triggers[trigger];
  }
}

export function ruleConflict(rule, rules) {
  if (!rule.button && !rule.modifiers) return '请为左键选择至少一个修饰键，保留正常点击和拖动。';
  if (!rule.enabled) return;
  const edges = ['down', 'up'];
  const motion = ['draw', 'simulate'];
  for (const other of rules) {
    if (!other.enabled || rule.id === other.id || rule.app !== other.app ||
        rule.button !== other.button || rule.modifiers !== other.modifiers) continue;
    // A free wheel uses button 2 in storage but does not involve a middle press.
    if ((rule.trigger === 'scroll') !== (other.trigger === 'scroll')) continue;
    if (edges.includes(rule.trigger) !== edges.includes(other.trigger)) {
      return '该按键和修饰键组合下，按下与松开只能互相搭配。请先停用冲突的手势。';
    }
    if (rule.trigger !== other.trigger && motion.includes(rule.trigger) && motion.includes(other.trigger)) {
      return '该按键和修饰键组合下，绘图和模拟触摸板只能启用一种。';
    }
    if (rule.trigger === other.trigger && rule.secondary === other.secondary &&
        rule.path.length === other.path.length &&
        rule.path.every(([x, y], i) => x === other.path[i][0] && y === other.path[i][1])) {
      return '此手势已有启用的规则。请先修改手势或停用原规则。';
    }
  }
}

function openDialog(host, title, accept = '保存') {
  const dialog = document.createElement('dialog');
  dialog.className = 'mouse-rule-dialog';
  dialog.setAttribute('aria-labelledby', 'mouse-rule-title');
  dialog.innerHTML = `
    <h3 id="mouse-rule-title"></h3>
    <div class="mouse-stack" data-body></div>
    <p data-error role="alert"></p>
    <div class="mouse-actions">
      <button type="button" class="light-button" data-cancel>取消</button>
      <button type="button" class="primary-button" data-submit></button>
    </div>`;
  dialog.querySelector('h3').textContent = title;
  const cancel = dialog.querySelector('[data-cancel]');
  const submit = dialog.querySelector('[data-submit]');
  const body = dialog.querySelector('[data-body]');
  if (accept) submit.textContent = accept;
  else {
    submit.hidden = true;
    cancel.textContent = '知道了';
  }
  cancel.onclick = () => dialog.close();
  dialog.onclose = () => dialog.remove();
  dialog.onkeydown = event => event.stopPropagation();
  host.append(dialog);
  return {
    body,
    show(save) {
      submit.onclick = async () => {
        submit.disabled = true;
        try {
          await save();
          dialog.close();
        } catch (error) {
          dialog.querySelector('[data-error]').textContent = error.message || String(error);
        } finally {
          submit.disabled = false;
        }
      };
      dialog.showModal();
    }
  };
}

function editRule(host, app, rule, save) {
  const dialog = openDialog(host, (rule ? '编辑手势' : '新增手势') + ' · ' + app.name);
  const { body } = dialog;
  body.classList.add('mouse-rule-fields');
  body.innerHTML = `
    <div class="mouse-row">
      <label>按键<select data-button></select></label>
      <label>手势<select data-trigger></select></label>
      <label data-secondary><span></span><select></select></label>
    </div>
    <div class="mouse-row" data-modifiers>修饰键</div>
    <div data-drawing></div>
    <div data-action></div>
    <label>备注<input type="text" maxlength="256" placeholder="留空时提示动作，仅填空格可隐藏提示" data-note></label>
    <div class="mouse-row">
      <label><input type="checkbox" data-enabled>启用</label>
      <label><input type="checkbox" data-cursor>光标</label>
      <span class="mouse-muted"></span>
    </div>`;
  const find = selector => body.querySelector(selector);
  const button = find('[data-button]');
  const trigger = find('[data-trigger]');
  const secondary = find('[data-secondary] select');
  const drawing = find('[data-drawing]');
  const action = find('[data-action]');
  const note = find('[data-note]');
  const enabled = find('[data-enabled]');
  const cursor = find('[data-cursor]');
  buttons.forEach((name, i) => button.add(new Option(name, i)));
  for (const [value, name] of Object.entries(triggers)) trigger.add(new Option(name, value));
  button.value = rule?.button ?? 1;
  trigger.value = rule?.trigger ?? 'draw';
  note.value = rule?.note ?? '';
  enabled.checked = rule?.enabled ?? true;
  cursor.checked = rule?.cursor ?? false;
  find('.mouse-muted').textContent = cursorInfo;
  const modifiers = modifierNames.map((name, i) => {
    const label = document.createElement('label');
    const check = document.createElement('input');
    check.type = 'checkbox';
    check.checked = Boolean(rule?.modifiers & (1 << i));
    label.title = ['Control', 'Option', 'Shift', 'Command', 'Fn'][i];
    label.append(check, name);
    find('[data-modifiers]').append(label);
    return check;
  });

  let getPath;
  // Keep the shortcut or script draft when switching to simulation and back.
  const editors = new Map();
  function updateTrigger() {
    const chord = trigger.value === 'chord';
    const scroll = trigger.value === 'scroll';
    const wheel = trigger.value === 'wheel' || scroll;
    button.parentElement.hidden = scroll;
    secondary.previousElementSibling.textContent = scroll ? '方向' : '同时触发';
    secondary.parentElement.hidden = !chord && !wheel;
    secondary.replaceChildren();
    if (chord || wheel) {
      (chord ? buttons : wheels).forEach((name, i) => secondary.add(new Option(name, i)));
      secondary.value = trigger.value === rule?.trigger ? rule.secondary : 0;
    }
    updateChord();
    drawing.hidden = trigger.value !== 'draw';
    if (!drawing.hidden) getPath ??= renderDrawing(drawing, rule?.path ?? []);
    const simulate = trigger.value === 'simulate';
    if (!editors.has(simulate)) {
      const panel = document.createElement('div');
      panel.className = 'mouse-stack';
      editors.set(simulate, { panel, read: renderAction(panel, rule?.action, simulate) });
    }
    action.replaceChildren(editors.get(simulate).panel);
  }
  function updateChord() {
    if (trigger.value !== 'chord') return;
    for (const option of secondary.options) option.disabled = option.value === button.value;
    if (secondary.value === button.value) secondary.value = button.value === '0' ? 1 : 0;
  }
  trigger.onchange = updateTrigger;
  button.onchange = updateChord;
  updateTrigger();
  dialog.show(() => save({
    id: rule?.id ?? crypto.randomUUID(), app: app.id, enabled: enabled.checked,
    button: trigger.value === 'scroll' ? 2 : Number(button.value),
    trigger: trigger.value, secondary: Number(secondary.value),
    modifiers: modifiers.reduce((mask, box, i) => mask | (Number(box.checked) << i), 0),
    path: drawing.hidden ? [] : getPath(), action: editors.get(trigger.value === 'simulate').read(),
    cursor: cursor.checked, note: note.value
  }));
}

function editDrawing(host, drawing, save) {
  const dialog = openDialog(host, '绘图设置');
  const { body } = dialog;
  body.innerHTML = `
    <label><input type="checkbox" name="onlyAssigned">仅在已设置绘图手势的按键上启用绘图</label>
    <label><input type="checkbox" name="showTrail">显示轨迹</label>
    <label>轨迹颜色<input type="color" name="color"></label>
    <label>轨迹宽度<input type="range" min="1" max="12" name="width"><output></output> 点</label>
    <label>忽略距离<input type="range" min="3" max="80" name="threshold"><output></output> 点</label>
    <p class="mouse-muted">忽略拖动开始时的小幅移动，避免点击时误触。</p>
    <label><input type="checkbox" name="showHint">提示备注或动作</label>
    <label>提示时长<input type="range" min="0.2" max="3" step="0.1" name="hintDuration"><output></output> 秒</label>`;
  const draft = { ...drawing };
  for (const input of body.querySelectorAll('input')) {
    const key = input.name;
    if (input.type === 'checkbox') {
      input.checked = draft[key];
      input.onchange = () => { draft[key] = input.checked; };
    } else {
      input.value = draft[key];
      input.oninput = () => {
        draft[key] = input.type === 'range' ? input.valueAsNumber : input.value;
        if (input.type === 'range') input.nextElementSibling.value = input.value;
      };
      input.oninput();
    }
  }
  dialog.show(() => save(draft));
}

// Drop positions are offsets into the visible app's table, before removing the selection.
export function reorderRules(rules, app, selected, position) {
  const rows = rules.filter(rule => rule.app === app);
  const moving = rows.filter(rule => selected.has(rule.id));
  const rest = rows.filter(rule => !selected.has(rule.id));
  const index = rows.slice(0, position).filter(rule => !selected.has(rule.id)).length;
  rest.splice(index, 0, ...moving);
  let next = 0;
  return rules.map(rule => rule.app === app ? rest[next++] : rule);
}

export function copyRules(rules, items, app) {
  const result = rules.slice();
  let conflicts = 0;
  for (const item of items) {
    const copy = { ...item, app, id: crypto.randomUUID() };
    if (ruleConflict(copy, result)) {
      copy.enabled = false;
      conflicts++;
    }
    result.push(copy);
  }
  return { rules: result, conflicts };
}

function bindTransfers(panel, ctx, current, save) {
  const table = panel.querySelector('.mouse-rule-scroll');
  const file = panel.querySelector('input[type=file]');
  const drag = panel.querySelector('[data-drag]');
  const { config, notify } = ctx;
  const selectedRules = () => {
    const { visible, selected } = current();
    return visible.filter(rule => selected.has(rule.id));
  };
  const report = error => notify(error.message || String(error));

  async function importFile(files) {
    if (!files.length) return;
    if (files.length !== 1) return notify('请每次导入一个 DevKit 鼠标规则文件。');
    if (files[0].size > maxRuleBytes) return notify('规则文件不能超过 4 MiB。');
    const { app } = current();
    let text;
    try {
      text = new TextDecoder('utf-8', { fatal: true }).decode(await files[0].arrayBuffer());
    } catch {
      return notify('读取失败，请使用 UTF-8 编码的 JSON 规则文件。');
    }
    if (!panel.isConnected || app !== current().app) return;
    const items = parseRuleFile(text, app.id);
    await save({ rules: [...config.rules, ...items] }, items.map(rule => rule.id));
    notify('已导入 ' + items.length + ' 条手势，全部停用。请检查动作和脚本后再启用。');
  }

  panel.querySelector('[data-import]').onclick = () => file.click();
  file.onchange = () => {
    importFile([...file.files]).catch(report);
    file.value = '';
  };
  panel.querySelector('[data-export]').onclick = () => ctx.exportRules(selectedRules()).catch(report);
  drag.hidden = !ctx.native;
  drag.onmousedown = event => {
    if (event.button !== 0) return;
    event.preventDefault();
    ctx.dragRules(selectedRules()).catch(report);
  };

  // Keep the rule contents inside DevKit. Internal drags carry no AppleScript or text payload.
  let moving = false;
  let marker;
  function clearMarker() {
    marker?.removeAttribute('data-drop');
    marker = null;
  }
  function target(event) {
    const button = event.target.closest('[data-apps] button');
    const { app, visible } = current();
    if (button && button.value !== app.id) return { node: button, effect: 'copy', app: button.value };
    if (!table.contains(event.target)) return;
    const row = event.target.closest('tbody tr');
    if (!row) {
      const first = event.target.closest('thead');
      return { node: table, effect: first ? 'before' : 'after', position: first ? 0 : visible.length };
    }
    const rect = row.getBoundingClientRect();
    const before = event.clientY < rect.top + rect.height / 2;
    return { node: row, effect: before ? 'before' : 'after', position: row.sectionRowIndex + (before ? 0 : 1) };
  }
  table.ondragstart = event => {
    if (!event.target.closest('tbody tr')) return;
    moving = true;
    event.dataTransfer.effectAllowed = 'copyMove';
    event.dataTransfer.setData('text/plain', `DevKit ${toolName}`);
  };
  panel.ondragend = () => { moving = false; clearMarker(); };
  panel.ondragleave = event => {
    if (!panel.contains(event.relatedTarget)) clearMarker();
  };
  panel.ondragover = event => {
    event.preventDefault();
    clearMarker();
    const drop = moving ? target(event) :
      Array.from(event.dataTransfer.types).includes('Files') && { node: table, effect: 'copy' };
    if (!drop) {
      event.dataTransfer.dropEffect = 'none';
      return;
    }
    marker = drop.node;
    marker.dataset.drop = drop.effect;
    event.dataTransfer.dropEffect = drop.effect === 'copy' ? 'copy' : 'move';
  };
  panel.ondrop = async event => {
    event.preventDefault();
    clearMarker();
    if (!moving) return importFile([...event.dataTransfer.files]).catch(report);
    moving = false;
    const drop = target(event);
    if (!drop) return;
    try {
      if (drop.effect === 'copy') {
        const items = selectedRules();
        const { rules, conflicts } = copyRules(config.rules, items, drop.app);
        await save({ rules });
        notify('已复制 ' + items.length + ' 条手势' + (conflicts ? '，因冲突停用 ' + conflicts + ' 条。' : '。'));
      } else {
        const { app, selected } = current();
        await save({ rules: reorderRules(config.rules, app.id, selected, drop.position) });
      }
    } catch (error) {
      report(error);
    }
  };
}

export function renderRules(host, ctx) {
  const { config, selection } = ctx;
  const apps = [allApps, ...config.apps];
  let app = apps.find(item => item.id === selection.ruleApp) ?? allApps;
  let visible;
  let selected;
  let anchor;
  host.innerHTML = `
    <div class="mouse-rules">
      <section class="mouse-card mouse-rule-apps">
        <h3>应用程序名称</h3>
        <div data-apps></div>
        <p class="mouse-muted">单个应用的手势优先于所有应用程序的同一手势。</p>
        <footer>
          <button class="light-button" data-add-app title="添加应用程序" aria-label="添加应用程序">＋</button>
          <button class="light-button" data-remove-app title="移除应用程序" aria-label="移除应用程序">−</button>
        </footer>
      </section>
      <section class="mouse-card mouse-rule-list">
        <div class="mouse-rule-scroll" tabindex="0">
          <table aria-label="手势规则">
            <colgroup><col><col><col><col><col><col></colgroup>
            <thead><tr><th>启用</th><th>修饰键</th><th>手势</th><th>动作</th><th data-cursor>光标</th><th>备注</th></tr></thead>
            <tbody></tbody>
          </table>
          <p class="mouse-muted" data-empty></p>
        </div>
        <footer>
          <button class="primary-button" data-new>＋ 新增手势</button>
          <button class="light-button" data-edit>编辑</button>
          <button class="light-button" data-remove>删除</button>
          <button class="plain-button" data-all>全选</button>
          <input type="file" accept=".json,application/json" hidden>
          <button class="light-button" data-import title="导入到当前应用，默认停用">导入</button>
          <button class="light-button" data-export title="导出选中的手势">导出</button>
          <button class="light-button" data-drag title="按住并拖到访达以导出所选手势">拖到访达</button>
          <button class="light-button" data-settings>绘图设置</button>
          <button class="plain-button" data-help>阅读须知</button>
          <button class="plain-button" data-reset>重置</button>
        </footer>
      </section>
    </div>`;
  const find = selector => host.querySelector(selector);
  const list = find('[data-apps]');
  const table = find('tbody');
  const removeApp = find('[data-remove-app]');
  find('[data-cursor]').title = cursorInfo;

  async function save(changes, ids = selection.ruleIds) {
    if (changes.rules?.length > maxRules) throw new Error('手势规则总数不能超过 ' + maxRules + ' 条。');
    const previous = selection.ruleIds;
    selection.ruleIds = ids;
    if (!await ctx.save({ ...config, ...changes })) {
      selection.ruleIds = previous;
      throw new Error(ctx.saveError() || '保存失败，请重试。');
    }
  }

  function saveRule(rule) {
    const error = ruleConflict(rule, config.rules);
    if (error) throw new Error(error);
    const rules = config.rules.slice();
    const index = rules.findIndex(item => item.id === rule.id);
    if (index < 0) rules.push(rule);
    else rules[index] = rule;
    return save({ rules }, [rule.id]);
  }

  function highlight(ids) {
    selected = new Set(ids);
    selection.ruleIds = [...selected];
    visible.forEach((rule, index) => {
      const row = table.rows[index];
      if (selected.has(rule.id)) row.setAttribute('aria-selected', 'true');
      else row.removeAttribute('aria-selected');
    });
    find('[data-edit]').disabled = selected.size !== 1;
    find('[data-all]').disabled = !visible.length;
    find('[data-all]').textContent = selected.size && selected.size === visible.length ? '取消全选' : '全选';
    find('[data-remove]').textContent = selected.size > 1 ? '删除 ' + selected.size : '删除';
    for (const key of ['remove', 'export', 'drag']) find('[data-' + key + ']').disabled = !selected.size;
  }

  function select(index, event) {
    const id = visible[index].id;
    if (event.shiftKey && anchor >= 0) {
      highlight(visible.slice(Math.min(index, anchor), Math.max(index, anchor) + 1).map(rule => rule.id));
    } else {
      anchor = index;
      if (event.metaKey || event.ctrlKey) {
        if (selected.has(id)) selected.delete(id);
        else selected.add(id);
        highlight(selected);
      } else highlight([id]);
    }
  }

  const extend = event => event.metaKey || event.ctrlKey || event.shiftKey;
  function addRow(rule, index) {
    const row = table.insertRow();
    row.draggable = true;
    row.innerHTML = `
      <td><input type="checkbox"></td>
      <td></td>
      <td><button class="mouse-rule-gesture"></button></td>
      <td></td>
      <td><input type="checkbox"></td>
      <td><button class="mouse-rule-note"></button></td>`;
    const gesture = row.querySelector('.mouse-rule-gesture');
    const note = row.querySelector('.mouse-rule-note');
    const name = gestureLabel(rule);
    row.cells[1].textContent = modifierNames.filter((_, i) => rule.modifiers & (1 << i)).join('') || '–';
    gesture.textContent = name;
    if (rule.trigger === 'draw') gesture.append(pathIcon(rule.path));
    gesture.title = '编辑手势';
    row.cells[3].textContent = row.cells[3].title = actionLabel(rule.action);
    note.textContent = rule.note || ' ';
    note.title = rule.note || '点击修改备注';
    note.setAttribute('aria-label', '修改备注 ' + rule.note);
    row.onclick = event => {
      if (extend(event)) event.preventDefault();
      select(index, event);
    };
    row.ondragstart = () => {
      if (!selected.has(rule.id)) {
        anchor = index;
        highlight([rule.id]);
      }
    };
    row.ondblclick = event => {
      if (!extend(event) && !event.target.closest('input,button')) editRule(host, app, rule, saveRule);
    };
    gesture.onclick = event => {
      if (!extend(event)) editRule(host, app, rule, saveRule);
    };
    note.onclick = event => {
      if (extend(event)) return;
      const dialog = openDialog(host, '修改备注');
      dialog.body.innerHTML = '<input type="text" maxlength="256" aria-label="备注" placeholder="留空时提示动作，仅填空格可隐藏提示">';
      const input = dialog.body.firstElementChild;
      input.value = rule.note;
      input.onkeydown = event => {
        if (event.key === 'Enter' && !event.isComposing) input.closest('dialog').querySelector('[data-submit]').click();
      };
      dialog.show(() => saveRule({ ...rule, note: input.value }));
      input.select();
    };
    const inputs = row.querySelectorAll('input');
    inputs.forEach((input, i) => {
      const key = i ? 'cursor' : 'enabled';
      input.checked = rule[key];
      input.title = i ? cursorInfo : '启用手势';
      input.setAttribute('aria-label', (i ? '光标 ' : '启用 ') + name + ' ' + row.cells[3].textContent);
      input.onchange = async () => {
        input.disabled = true;
        try {
          await saveRule({ ...rule, [key]: input.checked });
        } catch (error) {
          input.checked = rule[key];
          input.disabled = false;
          ctx.notify(error.message);
        }
      };
    });
  }

  function showApp(item) {
    app = item;
    selection.ruleApp = item.id;
    for (const child of list.children) child.setAttribute('aria-pressed', String(child.value === item.id));
    removeApp.disabled = !item.id;
    visible = config.rules.filter(rule => rule.app === item.id);
    table.replaceChildren();
    visible.forEach(addRow);
    const ids = new Set(selection.ruleIds);
    anchor = visible.findIndex(rule => ids.has(rule.id));
    highlight(visible.filter(rule => ids.has(rule.id)).map(rule => rule.id));
    const empty = find('[data-empty]');
    empty.hidden = Boolean(visible.length);
    empty.textContent = item.id
      ? '尚未设置专属手势，仍使用所有应用程序的规则。'
      : '还没有全局手势，点击「新增手势」开始设置。';
    const active = table.querySelector('[aria-selected]');
    const scroll = find('.mouse-rule-scroll');
    scroll.scrollTop = active ? Math.max(0, active.offsetTop - scroll.clientHeight / 2) : 0;
  }

  bindTransfers(find('.mouse-rules'), ctx, () => ({ app, visible, selected }), save);
  find('[data-all]').onclick = () => {
    anchor = 0;
    highlight(selected.size === visible.length ? [] : visible.map(rule => rule.id));
  };
  find('.mouse-rule-scroll').onkeydown = event => {
    if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'a') {
      event.preventDefault();
      anchor = 0;
      highlight(visible.map(rule => rule.id));
    }
  };

  for (const item of apps) {
    const button = document.createElement('button');
    button.value = item.id;
    button.title = item.id || item.name;
    const icon = item.id && ctx.appIcon(item.id);
    if (icon) {
      const image = document.createElement('img');
      image.alt = '';
      image.src = icon;
      button.append(image);
    } else button.innerHTML = ctx.icon(item.id ? 'package' : 'grid', 18);
    const name = document.createElement('span');
    name.textContent = item.name;
    button.append(name);
    button.onclick = () => showApp(item);
    list.append(button);
  }
  showApp(app);
  const current = list.querySelector('[aria-pressed=true]');
  list.scrollTop = Math.max(0, current.offsetTop - list.clientHeight / 2);
  list.scrollLeft = Math.max(0, current.offsetLeft - list.clientWidth / 2);

  find('[data-add-app]').onclick = async () => {
    try {
      const item = await ctx.addApp();
      if (!item) return;
      const existing = apps.find(candidate => candidate.id === item.id);
      if (existing) return showApp(existing);
      selection.ruleApp = item.id;
      await save({ apps: [...config.apps, item] });
    } catch (error) {
      selection.ruleApp = app.id;
      ctx.notify(error.message || String(error));
    }
  };
  removeApp.onclick = () => {
    const dialog = openDialog(host, '移除「' + app.name + '」？', '移除');
    dialog.body.textContent = '该应用的专属手势会一并删除。按键黑名单和平滑滚轮设置不受影响。';
    dialog.show(() => save({
      apps: config.apps.filter(item => item.id !== app.id),
      rules: config.rules.filter(rule => rule.app !== app.id)
    }));
  };
  find('[data-new]').onclick = () => editRule(host, app, null, saveRule);
  find('[data-edit]').onclick = () => editRule(host, app, visible.find(rule => selected.has(rule.id)), saveRule);
  find('[data-remove]').onclick = () => {
    const items = visible.filter(rule => selected.has(rule.id));
    const dialog = openDialog(host, '删除选中的 ' + items.length + ' 条手势？', '删除');
    dialog.body.textContent = items.length === 1
      ? [app.name, gestureLabel(items[0]), actionLabel(items[0].action)].join(' · ')
      : '将从「' + app.name + '」中移除全部选中手势。';
    dialog.show(() => save({ rules: config.rules.filter(rule => !selected.has(rule.id)) }));
  };
  find('[data-reset]').onclick = () => {
    const dialog = openDialog(host, '重置「' + app.name + '」的手势？', '重置');
    dialog.body.textContent = app.id
      ? '删除该应用的专属手势，恢复使用所有应用程序的规则。'
      : '用预置手势替换当前全局规则。单个应用的专属手势不受影响。';
    dialog.show(() => save({
      rules: [...defaults().rules.filter(rule => rule.app === app.id), ...config.rules.filter(rule => rule.app !== app.id)]
    }));
  };
  find('[data-settings]').onclick = () => editDrawing(host, config.drawing, drawing => save({ drawing }));
  find('[data-help]').onclick = () => {
    const dialog = openDialog(host, '阅读须知', '');
    dialog.body.innerHTML = `
      <p>从图示红点起笔，按住对应按键画出轨迹后松开。点击手势可编辑规则，点击备注可单独修改提示。</p>
      <p>点击动作可选中一行，按住 ⌘ 或 Ctrl 点选多行，按住 Shift 连选。拖动选中行调整顺序，拖到其他应用可复制，冲突的副本会自动停用。</p>
      <p>选中手势后可导出 DevKit 规则。将 JSON 拖入表格或点击「导入」可添加到当前应用。导入的手势全部停用，请先检查脚本。</p>
      <p>先按修饰键，再按鼠标。左键作为主按键时必须配合修饰键。勾选「光标」会在执行动作前激活手势起点下的窗口。</p>
      <p>专属手势优先，未匹配时使用全局规则。需要在特定应用中保留原按键功能时，请使用按键黑名单。</p>
      <p>同一按键与修饰键组合下，模拟触摸板与绘图不能同时启用。按下和松开可以搭配使用，不能与其他手势并用。</p>`;
    dialog.show();
  };
  return () => host.querySelectorAll('.mouse-rule-dialog[open]').forEach(dialog => dialog.close());
}
