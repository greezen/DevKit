import { mountPanel } from '../../tool-panel.js';
import { transformUrl } from './transform.js';

export default {
  id: 'url', title: 'URL 编解码', subtitle: '对 URL 或单个参数值进行百分号编码与解码。',
  icon: 'url', order: 60, group: '编码与解码',
  mount(container, ctx) {
    const modes = [['encode', '编码'], ['decode', '解码']].map(([direction, name]) => ({
      name, action: name,
      fields: [
        {
          name: 'scope', label: '处理范围', initial: 'component',
          options: [['component', '参数值'], ['uri', '完整 URL']],
          hint: '完整 URL 模式保留 /、?、& 等分隔符。',
        },
        { name: 'text', label: '待' + name + '的文本', type: 'textarea', placeholder: direction === 'encode' ? '输入 URL 或参数值' : '粘贴含百分号编码的文本' },
      ],
      run: ({ text, scope }) => transformUrl(text, direction, scope),
    }));
    return mountPanel(container, ctx, modes);
  },
};
