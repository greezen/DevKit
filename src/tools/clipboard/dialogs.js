import { entryTitle } from './model.js';

function createDialog(container, title, className) {
  const dialog = document.createElement('dialog');
  dialog.className = className;
  dialog.setAttribute('aria-label', title);
  container.append(dialog);
  dialog.onclose = () => dialog.remove();
  return dialog;
}

export function choose(container, title, choices, icon, run) {
  const dialog = createDialog(container, title, 'clip-menu');
  dialog.innerHTML = `
    <label>${icon('search', 17)}<input type="search" autocomplete="off" spellcheck="false"><kbd>Esc</kbd></label>
    <div role="listbox" id="clip-commands"></div>`;
  const input = dialog.querySelector('input');
  input.placeholder = title;
  input.setAttribute('aria-label', title);
  input.setAttribute('role', 'combobox');
  input.setAttribute('aria-controls', 'clip-commands');
  input.setAttribute('aria-expanded', 'true');
  const list = dialog.lastElementChild;
  dialog.onclick = event => {
    if (event.target === dialog) dialog.close();
  };
  let selected;
  function select(index) {
    const rows = list.children;
    if (!rows.length) return;
    rows[selected]?.setAttribute('aria-selected', 'false');
    selected = (index + rows.length) % rows.length;
    rows[selected].setAttribute('aria-selected', 'true');
    rows[selected].scrollIntoView({ block: 'nearest' });
    input.setAttribute('aria-activedescendant', rows[selected].id);
  }
  input.oninput = () => {
    list.replaceChildren();
    input.removeAttribute('aria-activedescendant');
    const query = input.value.trim().toLowerCase();
    for (const action of choices.filter(item => item.label.toLowerCase().includes(query))) {
      const button = document.createElement('button');
      button.id = 'clip-command-' + list.childElementCount;
      button.tabIndex = -1;
      button.setAttribute('role', 'option');
      button.classList.toggle('clip-danger', ['delete', 'clear'].includes(action.id));
      button.innerHTML = '<span></span><kbd></kbd>';
      button.firstElementChild.textContent = action.label;
      button.lastElementChild.textContent = action.shortcut || '';
      button.lastElementChild.hidden = !action.shortcut;
      button.onclick = () => {
        dialog.close();
        run(action.id);
      };
      list.append(button);
    }
    if (!list.childElementCount) list.textContent = '没有匹配的选项';
    select(0);
  };
  input.onkeydown = event => {
    if (event.isComposing || event.keyCode === 229) return;
    if (event.key === 'Enter') {
      event.preventDefault();
      if (!event.repeat) list.children[selected]?.click();
    } else if (event.key === 'ArrowUp' || event.key === 'ArrowDown') {
      event.preventDefault();
      select(selected + (event.key === 'ArrowUp' ? -1 : 1));
    }
  };
  dialog.showModal();
  input.oninput();
  input.focus();
}

const forms = {
  clear: ['批量删除', '删除记录', `
    <label>删除范围<select name="minutes">
      <option value="5">最近 5 分钟</option><option value="15">最近 15 分钟</option>
      <option value="30">最近 30 分钟</option><option value="60">最近 1 小时</option>
      <option value="1440">最近 24 小时</option><option value="0">全部记录</option>
    </select></label>
    <label class="clip-check"><input type="checkbox" name="includePinned">同时删除置顶记录</label>
    <p>此操作涵盖所有类型和搜索结果之外的记录，删除后无法恢复。</p>`],
  delete: ['删除这条记录？', '删除', '<strong></strong><p>记录删除后无法恢复。</p>'],
  rename: ['重命名', '保存', '<label>记录名称<input name="title" maxlength="100" placeholder="留空可恢复默认名称"></label>'],
  edit: ['编辑内容', '保存', `
    <label>文本内容<textarea name="text" rows="8" required spellcheck="false"></textarea></label>
    <p>保存后将用纯文本替换原内容及格式。</p>`],
  snippet: ['保存为全局短语', '保存短语', `
    <label>短语名称<input name="title" maxlength="100" required></label>
    <label>缩写<input name="trigger" placeholder=":example" required maxlength="33"></label>
    <p>内容将写入本机的明文短语库。新短语默认停用，请在「全局短语」中启用。</p>`]
};

export function editDialog(container, type, item, submit) {
  const [title, accept, fields] = forms[type];
  const dialog = createDialog(container, title, 'clip-dialog');
  dialog.innerHTML = `<form autocomplete="off">
    <h2>${title}</h2>${fields}<p role="alert"></p>
    <footer><button type="button" class="light-button">取消</button>
    <button class="primary-button" type="submit">${accept}</button></footer></form>`;
  const form = dialog.firstElementChild;
  const cancel = form.querySelector('button[type=button]');
  const save = form.querySelector('[type=submit]');
  cancel.onclick = () => dialog.close();
  if (type === 'delete' || type === 'clear') {
    save.classList.add('clip-destructive');
    cancel.autofocus = true;
  }
  if (type === 'delete') form.querySelector('strong').textContent = entryTitle(item).slice(0, 100);
  if (type === 'rename') form.elements.title.value = item.name;
  if (type === 'edit') form.elements.text.value = item.text;
  if (type === 'snippet') form.elements.title.value = entryTitle(item).slice(0, 40);
  form.onsubmit = async event => {
    event.preventDefault();
    if (save.disabled) return;
    cancel.disabled = save.disabled = true;
    dialog.oncancel = e => e.preventDefault();
    try {
      await submit(form.elements);
      dialog.close();
    } catch (error) {
      form.querySelector('[role=alert]').textContent = error.message || String(error);
    } finally {
      cancel.disabled = save.disabled = false;
      dialog.oncancel = null;
    }
  };
  dialog.showModal();
  if (type === 'rename' || type === 'snippet') form.elements.title.select();
}
