// Browser preview keeps its own library. Desktop storage and script execution belong to Rust.
const storageKey = 'devkit.snippets.preview.v1';
export const triggerPattern = /^:[A-Za-z0-9_-]{1,32}$/;

export function normalizeTrigger(value) {
  return value.replace(/[：Ａ-Ｚａ-ｚ０-９＿－]/g, c => String.fromCharCode(c.charCodeAt(0) - 0xfee0));
}

export function previewStore(storage) {
  function list() {
    const stored = storage.getItem(storageKey);
    if (stored === null) return [];
    const records = JSON.parse(stored);
    if (!Array.isArray(records)) throw new Error('无法读取浏览器中的短语库。');
    return records.map(item => ({ ...item, trigger: normalizeTrigger(item.trigger) }));
  }
  return {
    list,
    save(snippet) {
      const item = { ...snippet, name: snippet.name.trim(), trigger: normalizeTrigger(snippet.trigger.trim()) };
      if (!item.name) throw new Error('请输入短语名称。');
      if (!triggerPattern.test(item.trigger)) throw new Error('缩写须使用冒号加 1–32 个字母、数字、下划线或连字符。');
      if (new TextEncoder().encode(item.body).length > 256 * 1024) throw new Error('短语内容不能超过 256 KiB。');
      const records = list();
      for (const other of records) {
        if (other.id === item.id) continue;
        if (other.trigger === item.trigger) throw new Error(`缩写 ${item.trigger} 已被使用。`);
        if (other.enabled && item.enabled &&
            (other.trigger.startsWith(item.trigger) || item.trigger.startsWith(other.trigger))) {
          throw new Error(`缩写与已启用的 ${other.trigger} 前缀冲突。`);
        }
      }
      const existing = records.findIndex(other => other.id === item.id);
      if (existing < 0) records.unshift(item);
      else records[existing] = item;
      storage.setItem(storageKey, JSON.stringify(records));
      return item;
    },
    remove(id) {
      storage.setItem(storageKey, JSON.stringify(list().filter(item => item.id !== id)));
    },
    render(id) {
      const item = list().find(item => item.id === id);
      if (!item?.enabled) throw new Error('请先保存并启用此短语。');
      if (item.kind !== 'text') throw new Error('脚本需要在桌面版中执行。');
      return item.body;
    }
  };
}
