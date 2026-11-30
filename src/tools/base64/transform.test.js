import test from 'node:test';
import assert from 'node:assert/strict';
import { encodeBase64, decodeBase64 } from './transform.js';

test('Base64 round-trips UTF-8, BOM and large texts in both alphabets', () => {
  for (const format of ['standard', 'url']) {
    for (const text of ['', 'f', 'fo', 'foo', '\uFEFF\0中文🐋', '编码与解码🧰'.repeat(10000)]) {
      const expected = Buffer.from(text).toString(format === 'url' ? 'base64url' : 'base64');
      assert.equal(encodeBase64(text, format), expected);
      assert.equal(decodeBase64(expected, format), text);
    }
  }
  assert.equal(decodeBase64(' Zg\n== ', 'standard'), 'f');
  assert.equal(decodeBase64('Zg', 'standard'), 'f');
});

test('Base64 rejects invalid alphabets, lengths, padding, pad bits and binary text', () => {
  for (const value of ['?', 'a', 'Z=g=', 'Zg=', 'Zg===', 'Zm8==', 'Zh==', '__8']) {
    assert.throws(() => decodeBase64(value, 'standard'));
  }
  assert.throws(() => decodeBase64('/w==', 'standard'), /UTF-8/);
  assert.throws(() => decodeBase64('/w==', 'url'), /Base64/);
});
