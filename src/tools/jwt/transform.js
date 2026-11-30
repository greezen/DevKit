import { fromBase64, readText, textBytes, toBase64 } from '../../encoding.js';

const hashes = new Map([['HS256', 'SHA-256'], ['HS384', 'SHA-384'], ['HS512', 'SHA-512']]);
export const jwtAlgorithms = [...hashes.keys()];

function jsonObject(text, name) {
  let value;
  try {
    value = JSON.parse(text);
  } catch {
    throw new Error(name + ' 的 JSON 语法无效');
  }
  if (!value || typeof value !== 'object' || Array.isArray(value)) throw new Error(name + ' 必须为 JSON 对象');
  return value;
}

function compactBytes(part) {
  if (part.includes('=')) throw new Error('JWT 各段须使用无填充的 Base64URL');
  return fromBase64(part, true, false);
}

export function decodeJwt(token) {
  const parts = token.trim().split('.');
  if (parts.length !== 3 || !parts[0] || !parts[1]) throw new Error('请输入包含三段的 JWT（header.payload.signature）');
  const [encodedHeader, encodedPayload, signature] = parts;
  const headerText = readText(compactBytes(encodedHeader));
  const header = jsonObject(headerText, 'Header');
  if (typeof header.alg !== 'string' || !header.alg) throw new Error('Header 缺少 alg');
  if (header.b64 === false) throw new Error('JWT 不支持未编码的 Payload');
  const payloadText = readText(compactBytes(encodedPayload));
  const payload = jsonObject(payloadText, 'Payload');
  compactBytes(signature);
  return { header, payload, headerText, payloadText };
}

async function hmacKey(algorithm, secret, usage) {
  if (!hashes.has(algorithm)) throw new Error('请选择支持的 HMAC 算法');
  if (!secret.length) throw new Error('请输入 HMAC 密钥');
  return crypto.subtle.importKey('raw', textBytes(secret), { name: 'HMAC', hash: hashes.get(algorithm) }, false, [usage]);
}

export async function signJwt(payloadJson, algorithm, secret) {
  jsonObject(payloadJson, 'Payload');
  const key = await hmacKey(algorithm, secret, 'sign');
  const encodedHeader = toBase64(textBytes(JSON.stringify({ alg: algorithm, typ: 'JWT' })), true);
  // Preserve numeric literals and the user's JSON text without a parse/stringify round trip.
  const encodedPayload = toBase64(textBytes(payloadJson.trim()), true);
  const body = encodedHeader + '.' + encodedPayload;
  const signature = await crypto.subtle.sign('HMAC', key, textBytes(body));
  return body + '.' + toBase64(new Uint8Array(signature), true);
}

export async function verifyJwt(token, algorithm, secret) {
  const compact = token.trim();
  const { header } = decodeJwt(compact);
  if (header.alg !== algorithm) throw new Error('Header 的 alg 与所选验签算法不符');
  if ('crit' in header) throw new Error('此工具不支持 crit 扩展头');
  const key = await hmacKey(algorithm, secret, 'verify');
  const [head, payload, signature] = compact.split('.');
  return crypto.subtle.verify('HMAC', key, compactBytes(signature), textBytes(head + '.' + payload));
}
