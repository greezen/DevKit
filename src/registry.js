const manifests = import.meta.glob('./tools/*/index.js', { eager: true, import: 'default' });

export const tools = Object.values(manifests).sort((a, b) => a.order - b.order);
const ids = new Set(['all', 'favorites', 'modules']);
for (const tool of tools) {
  if (!/^[a-z][a-z0-9-]*$/.test(tool.id) || ids.has(tool.id) || typeof tool.mount !== 'function') {
    throw new Error(`工具注册失败：${tool.id}`);
  }
  ids.add(tool.id);
}
