export function transformUrl(input, direction, scope) {
  const whole = scope === 'uri';
  try {
    if (direction === 'encode') return whole ? encodeURI(input) : encodeURIComponent(input);
    return whole ? decodeURI(input) : decodeURIComponent(input);
  } catch {
    throw new Error(direction === 'encode' ? '文本含有不完整的 Unicode 字符' : '百分号编码无效，请检查 % 后的十六进制数与 UTF-8 字节');
  }
}
