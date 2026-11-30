import { readdirSync } from 'node:fs';
import { resolve } from 'node:path';
import { defineConfig } from 'vite';

const input = [resolve('index.html')];
for (const tool of readdirSync('src/tools', { withFileTypes: true })) {
  if (!tool.isDirectory()) continue;
  const dir = resolve('src/tools', tool.name);
  for (const file of readdirSync(dir)) {
    if (file.endsWith('.html')) input.push(resolve(dir, file));
  }
}

export default defineConfig({
  clearScreen: false,
  server: { host: 'localhost', port: 1420, strictPort: true },
  build: { target: ['safari15', 'chrome97'], rollupOptions: { input } }
});
