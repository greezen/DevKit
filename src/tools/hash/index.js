import { mountPanel } from '../../tool-panel.js';
import { digestAlgorithms, hashText } from './transform.js';

export default {
  id: 'hash', title: 'Hash 摘要', subtitle: '计算 UTF-8 文本的十六进制摘要。',
  icon: 'hash', order: 50, group: '安全与摘要',
  mount(container, ctx) {
    return mountPanel(container, ctx, [{
      name: '计算', action: '计算摘要', outputTitle: '十六进制摘要',
      fields: [
        { name: 'algorithm', label: '摘要算法', options: digestAlgorithms.map((id) => [id, id]), initial: 'SHA-256' },
        { name: 'text', label: 'UTF-8 文本', type: 'textarea', placeholder: '输入需要计算摘要的文本' },
      ],
      run: ({ text, algorithm }) => hashText(text, algorithm),
    }]);
  },
};
