import { fromBase64, readText, textBytes, toBase64 } from '../../encoding.js';

export function encodeBase64(text, format) {
  return toBase64(textBytes(text), format === 'url');
}

export function decodeBase64(value, format) {
  return readText(fromBase64(value, format === 'url'));
}
