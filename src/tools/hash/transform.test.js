import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { hashText, digestAlgorithms } from './transform.js';

test('SHA digests match Node crypto for empty and Unicode input', async () => {
  for (const algorithm of digestAlgorithms) {
    for (const text of ['', '本地处理\0🦦']) {
      const expected = createHash(algorithm.replace('-', '').toLowerCase()).update(text).digest('hex');
      assert.equal(await hashText(text, algorithm), expected);
    }
  }
  await assert.rejects(hashText('abc', 'unknown'));
});
