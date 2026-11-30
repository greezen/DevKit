import test from 'node:test';
import assert from 'node:assert/strict';
import { transformUrl } from './transform.js';

test('URL distinguishes encoded parameters from complete URL delimiters', () => {
  const url = 'https://example.com/a b?参数=一&v=1';
  const encoded = transformUrl(url, 'encode', 'uri');
  assert.ok(encoded.includes('/a%20b?') && encoded.includes('&v='));
  assert.equal(transformUrl(encoded, 'decode', 'uri'), url);
  assert.equal(transformUrl('/a +?&=', 'encode', 'component'), '%2Fa%20%2B%3F%26%3D');
  assert.equal(transformUrl('%2F+', 'decode', 'component'), '/+');
  assert.equal(transformUrl('%2F', 'decode', 'uri'), '%2F');
  assert.throws(() => transformUrl('%E0%A4%A', 'decode', 'component'), /百分号/);
});
