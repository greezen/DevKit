import './tool-panel.css';

function element(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined) node.textContent = text;
  return node;
}

function button(label, className) {
  const node = element('button', className, label);
  node.type = 'button';
  return node;
}

function addField(form, field, value) {
  const label = element('label', 'tp-field');
  label.append(element('span', 'tp-label', field.label));
  let control;
  if (field.options) {
    control = element('select');
    for (const [key, text] of field.options) control.add(new Option(text, key));
  } else if (field.type === 'textarea') {
    control = element('textarea', 'tp-editor');
    control.rows = field.rows || 9;
    control.spellcheck = false;
  } else {
    control = element('input');
    control.type = field.type || 'text';
    control.autocomplete = 'off';
    control.spellcheck = false;
    if (field.min !== undefined) control.min = String(field.min);
    if (field.max !== undefined) control.max = String(field.max);
  }
  control.name = field.name;
  control.value = value ?? field.initial ?? '';
  if (field.placeholder) control.placeholder = field.placeholder;
  label.append(control);
  if (field.hint) label.append(element('small', 'tp-hint', field.hint));
  form.append(label);
  return control;
}

/** Modes receive plain field values. Only the mounted view holds inputs and results. */
export function mountPanel(container, ctx, modes) {
  let revision = 0;
  let active = 0;
  let controls = {};
  const drafts = [];

  function readValues() {
    return Object.fromEntries(Object.entries(controls).map(([name, control]) => [name, control.value]));
  }

  function render() {
    revision++;
    const mode = modes[active];
    const panel = element('div', 'tool-panel');
    if (modes.length > 1) {
      const switcher = element('div', 'tp-switcher');
      switcher.setAttribute('aria-label', '操作模式');
      modes.forEach((item, index) => {
        const tab = button(item.name, 'tp-mode');
        tab.setAttribute('aria-pressed', String(index === active));
        tab.onclick = () => {
          if (index === active) return;
          drafts[active] = readValues();
          active = index;
          render();
        };
        switcher.append(tab);
      });
      panel.append(switcher);
    }

    const form = element('form', 'tp-grid');
    const inputCard = element('section', 'tp-card');
    const inputHeader = element('div', 'tp-head');
    inputHeader.append(element('h2', '', mode.inputTitle || '输入'));
    const fields = element('div', 'tp-fields');
    controls = {};
    const initial = drafts[active] ?? mode.initial?.() ?? {};
    for (const field of mode.fields) controls[field.name] = addField(fields, field, initial[field.name]);

    if (mode.fill) {
      const fill = button(mode.fill.label, 'tp-link');
      fill.onclick = () => {
        for (const [name, value] of Object.entries(mode.fill.values())) controls[name].value = value;
        invalidate();
      };
      inputHeader.append(fill);
    }
    const actions = element('div', 'tp-actions');
    const run = element('button', 'tp-primary', mode.action);
    run.type = 'submit';
    actions.append(run);
    inputCard.append(inputHeader, fields, actions);

    const outputCard = element('section', 'tp-card');
    const outputHeader = element('div', 'tp-head');
    const title = element('h2', '', mode.outputTitle || '输出');
    const copy = button('复制结果', 'tp-link');
    copy.disabled = true;
    const output = element('pre', 'tp-result');
    output.tabIndex = 0;
    output.setAttribute('aria-label', title.textContent);
    const message = element('p', 'tp-message');
    message.setAttribute('role', 'status');
    const idle = '运行后在此显示结果';
    let result;
    function invalidate() {
      revision++;
      result = undefined;
      run.disabled = false;
      copy.disabled = true;
      output.classList.add('tp-empty');
      output.textContent = idle;
      message.textContent = '';
      message.classList.remove('tp-error');
    }
    invalidate();
    form.addEventListener('input', invalidate);
    copy.onclick = async () => {
      if (result === undefined) return;
      try {
        await ctx.copy(result);
        ctx.notify('已复制结果');
      } catch {
        ctx.notify('复制失败，请选中结果后复制');
      }
    };
    form.onsubmit = async (event) => {
      event.preventDefault();
      invalidate();
      const ticket = revision;
      run.disabled = true;
      try {
        const value = await mode.run(readValues());
        if (ticket !== revision) return;
        result = typeof value === 'string' ? value : value.text;
        output.textContent = result || '（空字符串）';
        output.classList.toggle('tp-empty', !result);
        message.textContent = value.note || '已完成';
        copy.disabled = false;
      } catch (error) {
        if (ticket !== revision) return;
        output.textContent = '等待修正输入';
        message.textContent = error.message || '处理失败';
        message.classList.add('tp-error');
      } finally {
        if (ticket === revision) run.disabled = false;
      }
    };
    outputHeader.append(title, copy);
    outputCard.append(outputHeader, output, message);
    form.append(inputCard, outputCard);
    panel.append(form);
    container.replaceChildren(panel);
  }

  render();
  return () => { revision++; };
}
