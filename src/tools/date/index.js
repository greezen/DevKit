import { mountPanel } from '../../tool-panel.js';
import { describeDate, fromDateText, fromTimestamp } from './transform.js';

const currentEpoch = () => ({ value: String(Date.now()), unit: 'ms' });
const currentDate = () => ({ value: new Date().toISOString() });

export default {
  id: 'date', title: '日期转换', subtitle: '在 Unix 时间戳、UTC 与本地时间之间转换。',
  icon: 'date', order: 20, group: '生成与转换',
  mount(container, ctx) {
    return mountPanel(container, ctx, [
      {
        name: '时间戳 → 日期', action: '转换时间戳', outputTitle: '转换结果',
        initial: currentEpoch, fill: { label: '当前时间', values: currentEpoch },
        fields: [
          { name: 'value', label: 'Unix 时间戳', placeholder: '输入整数时间戳' },
          { name: 'unit', label: '时间戳单位', options: [['s', '秒'], ['ms', '毫秒']], initial: 'ms' },
        ],
        run: ({ value, unit }) => describeDate(fromTimestamp(value, unit)),
      },
      {
        name: '日期 → 时间戳', action: '转换日期', outputTitle: '转换结果',
        initial: currentDate, fill: { label: '当前时间', values: currentDate },
        fields: [
          { name: 'value', label: '日期时间', placeholder: '2026-01-01 08:00:00', hint: '支持 ISO 8601，或 YYYY-MM-DD HH:mm:ss。' },
          { name: 'zone', label: '输入省略时区时按', options: [['local', '系统本地时区'], ['utc', 'UTC']], initial: 'local' },
        ],
        run: ({ value, zone }) => describeDate(fromDateText(value, zone)),
      },
    ]);
  },
};
