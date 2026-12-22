import { version } from '../../../package.json';
import { formatJson } from './format.js';
import './json.css';

const sample = [
  '{',
  `  "name":"devkit","version":"${version}",`,
  '  "description":"Developer toolbox",',
  '  "tools":["json","jwt","base64"],',
  '  "settings":{"indent":2,"offline":true},',
  '  "platforms":["macOS","Windows","Linux"]',
  '}',
].join('\n');
const number = new Intl.NumberFormat('en-US');
const bytes = text => new TextEncoder().encode(text).length;
function sizeLabel(text) {
  const size = bytes(text);
  return size < 1024 ? `${size} B` : `${number.format(Math.round(size / 102.4) / 10)} KiB`;
}
const maxNumberedLines = 10000;

function highlight(node, value) {
  node.replaceChildren();
  if (value.length > 100000) { node.textContent = value; return; }
  const tokens = /("(?:\\[\s\S]|[^"\\])*")(\s*:)?|\b(?:true|false|null)\b|-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?/g;
  const fragment = document.createDocumentFragment();
  let previous = 0;
  for (const match of value.matchAll(tokens)) {
    fragment.append(value.slice(previous, match.index));
    const span = document.createElement('span');
    span.className = match[2] ? 'lex-key' : match[1] ? 'lex-string' : 'lex-literal';
    span.textContent = match[1] || match[0];
    fragment.append(span, match[2] || '');
    previous = match.index + match[0].length;
  }
  fragment.append(value.slice(previous));
  node.append(fragment);
}

export default {
  id: 'json', title: 'JSON 格式化', subtitle: '格式化、压缩并校验 JSON 数据。', icon: 'json', order: 10, group: '数据处理',
  mount(container, { icon, primaryKey, copy, paste, notify }) {
    container.innerHTML = `
      <div class="json-toolbar">
        <div class="json-actions"><button type="button" class="primary-button" data-format>${icon('wand',16)}格式化 <kbd>${primaryKey} ↵</kbd></button>
        <button type="button" class="plain-button" data-compact>${icon('compact',16)}压缩</button>
        <button type="button" class="plain-button" data-validate>${icon('checkCircle',16)}校验</button></div>
        <label class="indent-select">缩进<select aria-label="缩进"><option value="2">2 个空格</option><option value="4">4 个空格</option><option value="tab">Tab</option></select></label>
      </div>
      <div class="editors">
        <section class="editor input-editor">
          <header class="editor-head"><h2>${icon('file',17)}输入 JSON</h2><button class="small-action" data-sample>载入示例</button></header>
          <div class="input-code"><pre class="line-numbers" aria-hidden="true"></pre><textarea aria-label="输入 JSON" wrap="soft" spellcheck="false" autocapitalize="off" autocomplete="off" placeholder="在这里输入或粘贴 JSON…"></textarea></div>
          <footer class="editor-foot"><span data-in-stats></span><div><button class="footer-action" data-paste title="粘贴剪贴板文本">${icon('clipboard',14)}粘贴</button><button class="icon-button" data-clear aria-label="清空输入" title="清空输入">${icon('eraser',15)}</button></div></footer>
        </section>
        <section class="editor output-editor">
          <header class="editor-head"><h2>${icon('output',18)}输出结果</h2><span class="result-status" role="status"></span></header>
          <div class="output-code" tabindex="0" aria-label="JSON 结果"><pre class="line-numbers" aria-hidden="true"></pre><pre class="highlight"></pre></div>
          <footer class="editor-foot"><span data-out-stats></span><button class="footer-action" data-copy>${icon('copy',14)}复制结果</button></footer>
        </section>
      </div>
      <div class="json-summary" aria-label="处理信息"><div class="summary-title">${icon('sliders',17)}处理信息</div><div><span>输入大小</span><strong data-size-in></strong></div><div><span>输出大小</span><strong data-size-out></strong></div><div><span>处理耗时</span><strong data-duration></strong></div></div>`;
    const find = selector => container.querySelector(selector);
    const input = find('textarea');
    const leftGutter = find('.input-code .line-numbers');
    const rightGutter = find('.output-code .line-numbers');
    const output = find('.highlight');
    const status = find('.result-status');
    const indent = find('select');
    let result = '';
    let lastMode = 'format';

    function updateInput() {
      // Mirror logical lines so each number stays beside the first visual row, even after resize.
      const lines = input.value.split('\n');
      const count = lines.length <= maxNumberedLines ? lines.length : 0;
      while (leftGutter.childElementCount > count) leftGutter.lastElementChild.remove();
      for (let i = 0; i < count; i++) {
        const row = leftGutter.children[i] || leftGutter.appendChild(document.createElement('span'));
        const text = lines[i] || '\u200b';
        if (row.textContent !== text) row.textContent = text;
      }
      leftGutter.scrollTop = input.scrollTop;
      find('[data-in-stats]').textContent = `${input.value ? number.format(lines.length) : 0} 行`;
      find('[data-size-in]').textContent = sizeLabel(input.value);
      find('[data-clear]').disabled = !input.value;
    }
    function show(kind, label, value = '', message = '') {
      status.className = `result-status state-${kind}`;
      status.textContent = label;
      result = value;
      output.className = 'highlight' + (message ? ` editor-${kind}-message` : '');
      highlight(output, value);
      if (message) output.textContent = message;
      const lines = value ? value.split('\n').length : 0;
      rightGutter.textContent = lines <= maxNumberedLines ? Array.from({ length: lines }, (_, i) => i + 1).join('\n') : '';
      const scroller = find('.output-code');
      scroller.scrollTop = 0;
      scroller.scrollLeft = 0;
      find('[data-copy]').disabled = !value;
      find('[data-out-stats]').textContent = `${number.format(lines)} 行`;
      find('[data-size-out]').textContent = value ? sizeLabel(value) : '—';
      find('[data-duration]').textContent = '—';
    }
    function run(mode) {
      if (!input.value.trim()) {
        show('idle', '等待输入', '', '在左侧输入 JSON 后运行。');
        return;
      }
      const start = performance.now();
      try {
        let value;
        if (mode === 'validate') {
          JSON.parse(input.value);
          value = input.value;
        } else {
          const indentation = indent.value === 'tab' ? '\t' : ' '.repeat(Number(indent.value));
          value = formatJson(input.value, mode === 'compact' ? '' : indentation);
        }
        const milliseconds = Math.max(0, performance.now() - start);
        lastMode = mode;
        show('ok', mode === 'validate' ? '校验通过' : '有效 JSON', value);
        find('[data-duration]').textContent = milliseconds < 0.1 ? '< 0.1 ms' : `${milliseconds.toFixed(1)} ms`;
      } catch (error) {
        show('error', '处理失败', '', (error instanceof SyntaxError ? 'JSON 语法错误\n\n' : '') + error.message);
      }
    }
    function changed() {
      updateInput();
      show('idle', '待处理', '', '运行后在这里查看结果。');
    }
    input.addEventListener('input', changed);
    input.addEventListener('scroll', () => { leftGutter.scrollTop = input.scrollTop; });
    find('[data-format]').onclick = () => run('format');
    find('[data-compact]').onclick = () => run('compact');
    find('[data-validate]').onclick = () => run('validate');
    indent.onchange = () => run('format');
    find('[data-clear]').onclick = () => { input.value = ''; changed(); input.focus(); };
    find('[data-sample]').onclick = () => { input.value = sample; updateInput(); run(lastMode); };
    find('[data-copy]').onclick = async () => {
      try { await copy(result); notify('已复制结果'); }
      catch { notify('复制失败，请选中结果后复制'); }
    };
    find('[data-paste]').onclick = async () => {
      try { input.value = await paste(); changed(); input.focus(); }
      catch { notify('无法读取剪贴板，请直接粘贴到输入框'); input.focus(); }
    };
    input.value = sample;
    updateInput();
    run('format');
  }
};
