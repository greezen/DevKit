import { mountPanel } from '../../tool-panel.js';
import { decodeBase64, encodeBase64 } from './transform.js';

const format = { name: 'format', label: '编码格式', options: [['standard', '标准 Base64'], ['url', 'Base64URL（无填充）']], initial: 'standard' };

export default {
  id: 'base64', title: 'Base64 编解码', subtitle: '在 UTF-8 文本与 Base64、Base64URL 之间转换。',
  icon: 'base64', order: 70, group: '编码与解码',
  mount(container, ctx) {
    return mountPanel(container, ctx, [
      {
        name: '编码', action: '编码', outputTitle: 'Base64 结果',
        fields: [format, { name: 'text', label: 'UTF-8 文本', type: 'textarea', placeholder: '输入需要编码的文本' }],
        run: ({ text, format }) => encodeBase64(text, format),
      },
      {
        name: '解码', action: '解码', outputTitle: 'UTF-8 文本',
        fields: [format, { name: 'text', label: 'Base64 字符串', type: 'textarea', placeholder: '粘贴需要解码的 Base64' }],
        run: ({ text, format }) => decodeBase64(text, format),
      },
    ]);
  },
};
