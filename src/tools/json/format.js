// Validate with the platform parser, then move whitespace between tokens only.
// This preserves duplicate keys, numeric precision and the original string escapes.
const tokenPattern = /"(?:\\[\s\S]|[^"\\])*"|-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?|true|false|null|[{}\[\],:]/g;
const maxOutput = 16 * 1024 * 1024;

export function formatJson(source, indent = '  ') {
  JSON.parse(source);
  const tokens = source.match(tokenPattern);
  if (indent === '') return tokens.join('');
  if (!['  ', '    ', '\t'].includes(indent)) throw new Error('不支持的缩进');
  let depth = 0;
  let previous = '';
  let size = 0;
  const parts = [];
  for (const token of tokens) {
    const closing = token === '}' || token === ']';
    const afterOpen = previous === '{' || previous === '[';
    if (closing) depth--;
    let prefix = '';
    if ((closing && !afterOpen) || (!closing && (afterOpen || previous === ','))) {
      prefix = '\n' + indent.repeat(depth);
    } else if (previous === ':') {
      prefix = ' ';
    }
    size += prefix.length + token.length;
    if (size > maxOutput) throw new Error('格式化结果超过 16 MiB，请减少缩进或使用压缩');
    parts.push(prefix, token);
    if (token === '{' || token === '[') depth++;
    previous = token;
  }
  return parts.join('');
}
