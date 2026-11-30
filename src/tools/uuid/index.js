import { mountPanel } from '../../tool-panel.js';
import { generateUuids } from './transform.js';

export default {
  id: 'uuid', title: 'UUID 生成器', subtitle: '批量生成随机 UUID v4，每行一个。',
  icon: 'uuid', order: 40, group: '生成与转换',
  mount(container, ctx) {
    return mountPanel(container, ctx, [{
      name: '生成', action: '生成 UUID', inputTitle: '生成选项', outputTitle: '生成结果',
      fields: [
        { name: 'count', label: '数量', type: 'number', min: 1, max: 1000, initial: '1', hint: '每次最多生成 1,000 个。' },
        { name: 'format', label: '输出格式', options: [['lower', '标准小写'], ['upper', '标准大写'], ['compact', '小写 · 无连字符']], initial: 'lower' },
      ],
      run: ({ count, format }) => generateUuids(count, format),
    }]);
  },
};
