import test from 'node:test';
import assert from 'node:assert/strict';
import { generateUuids } from './transform.js';

test('UUID generates the requested cardinality, variant, version and casing', () => {
  const ids = generateUuids(1000, 'lower').split('\n');
  assert.equal(new Set(ids).size, 1000);
  assert.ok(ids.every((id) => /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(id)));
  assert.match(generateUuids('1', 'upper'), /^[A-F0-9-]{36}$/);
  assert.match(generateUuids(1, 'compact'), /^[a-f0-9]{32}$/);
  for (const n of [-1, 0, '1.5', 1001, 'bad']) assert.throws(() => generateUuids(n, 'lower'), /数量/);
});
