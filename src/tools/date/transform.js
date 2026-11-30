const isoPattern = /^(\d{4}|[+-]\d{6})-(\d{2})-(\d{2})(?:[ T](\d{2}):(\d{2})(?::(\d{2})(?:\.(\d{1,3}))?)?(Z|[+-]\d{2}:\d{2})?)?$/i;

export function fromTimestamp(input, unit) {
  const value = String(input).trim();
  if (!/^[+-]?\d+$/.test(value)) throw new Error('请输入整数时间戳，并选择正确的单位');
  const date = new Date(Number(value) * (unit === 's' ? 1000 : 1));
  if (!Number.isFinite(date.getTime())) throw new Error('时间戳超出支持的日期范围');
  return date;
}

export function fromDateText(input, zone) {
  const match = isoPattern.exec(input.trim());
  if (!match) throw new Error('请输入 YYYY-MM-DD 或 ISO 日期时间，毫秒最多 3 位');
  const [, yearText, monthText, dayText, hourText = '00', minuteText = '00', secondText = '00', fraction = '', offset] = match;
  const [year, month, day, hour, minute, second] = [yearText, monthText, dayText, hourText, minuteText, secondText].map(Number);
  const millisecond = Number(fraction.padEnd(3, '0'));
  if (yearText === '-000000' || month < 1 || month > 12 || day < 1 || day > 31 || hour > 23 || minute > 59 || second > 59) {
    throw new Error('日期或时间无效，请检查年月日、时分秒');
  }
  const date = new Date(0);
  if (offset || zone === 'utc') {
    date.setUTCFullYear(year, month - 1, day);
    date.setUTCHours(hour, minute, second, millisecond);
    if (date.getUTCDate() !== day) throw new Error('该日期不存在或超出支持范围');
  } else {
    date.setFullYear(year, month - 1, day);
    date.setHours(hour, minute, second, millisecond);
    if (date.getDate() !== day || date.getHours() !== hour || date.getMinutes() !== minute) {
      throw new Error('该日期或本地时间不存在，请检查日期和时区');
    }
  }
  if (offset && offset.toUpperCase() !== 'Z') {
    const hours = Number(offset.slice(1, 3));
    const minutes = Number(offset.slice(4, 6));
    if (hours > 23 || minutes > 59) throw new Error('时区偏移无效');
    const direction = offset.startsWith('+') ? 1 : -1;
    date.setTime(date.getTime() - direction * (hours * 60 + minutes) * 60000);
  }
  if (!Number.isFinite(date.getTime())) throw new Error('日期超出支持范围');
  return date;
}

export function describeDate(date) {
  const ms = date.getTime();
  const local = date.toLocaleString('zh-CN', { hourCycle: 'h23', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit', timeZoneName: 'short' });
  return [
    'Unix 秒       ' + Math.floor(ms / 1000),
    'Unix 毫秒     ' + ms,
    'UTC          ' + date.toISOString(),
    '本地时间      ' + local,
  ].join('\n');
}
