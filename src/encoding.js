const utf8Encoder = new TextEncoder();
const utf8Decoder = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true });

export function textBytes(value) {
  return utf8Encoder.encode(value);
}

export function readText(bytes) {
  try {
    return utf8Decoder.decode(bytes);
  } catch {
    throw new Error('解码得到的字节不是有效的 UTF-8 文本');
  }
}

export function toBase64(bytes, urlSafe = false) {
  const parts = [];
  for (let offset = 0; offset < bytes.length; offset += 8192) {
    parts.push(String.fromCharCode(...bytes.subarray(offset, offset + 8192)));
  }
  const encoded = btoa(parts.join(''));
  return urlSafe ? encoded.replaceAll('+', '-').replaceAll('/', '_').replace(/=+$/, '') : encoded;
}

export function fromBase64(input, urlSafe = false, allowWhitespace = true) {
  const value = allowWhitespace ? input.replace(/[\t\n\f\r ]/g, '') : input;
  const alphabet = urlSafe ? /^[\w-]*={0,2}$/ : /^[A-Za-z0-9+/]*={0,2}$/;
  if (!alphabet.test(value)) throw new Error('Base64 字符或填充位置无效，请确认编码格式');
  const standard = urlSafe ? value.replaceAll('-', '+').replaceAll('_', '/') : value;
  const unpadded = standard.replace(/=+$/, '');
  if (unpadded.length % 4 === 1 || (standard.includes('=') && standard.length % 4 !== 0)) {
    throw new Error('Base64 长度或填充无效');
  }
  const bytes = Uint8Array.from(atob(unpadded), (char) => char.charCodeAt(0));
  if (toBase64(bytes).replace(/=+$/, '') !== unpadded) throw new Error('Base64 末尾包含无效填充位');
  return bytes;
}
