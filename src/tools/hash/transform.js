import { textBytes } from '../../encoding.js';

export const digestAlgorithms = ['SHA-256', 'SHA-384', 'SHA-512', 'SHA-1'];

export async function hashText(text, algorithm) {
  if (!digestAlgorithms.includes(algorithm)) throw new Error('不支持此摘要算法');
  const bytes = new Uint8Array(await crypto.subtle.digest(algorithm, textBytes(text)));
  return Array.from(bytes, (byte) => byte.toString(16).padStart(2, '0')).join('');
}
