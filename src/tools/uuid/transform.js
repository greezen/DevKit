function randomUuid() {
  if (typeof crypto.randomUUID === 'function') return crypto.randomUUID();
  const bytes = crypto.getRandomValues(new Uint8Array(16));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  const hex = Array.from(bytes, (byte) => byte.toString(16).padStart(2, '0')).join('');
  return [hex.slice(0, 8), hex.slice(8, 12), hex.slice(12, 16), hex.slice(16, 20), hex.slice(20)].join('-');
}

export function generateUuids(count, format) {
  const total = Number(count);
  if (!Number.isInteger(total) || total < 1 || total > 1000) throw new Error('数量必须是 1 到 1000 的整数');
  const ids = Array.from({ length: total }, () => {
    const id = randomUuid();
    if (format === 'upper') return id.toUpperCase();
    if (format === 'compact') return id.replaceAll('-', '');
    return id;
  });
  return ids.join('\n');
}
