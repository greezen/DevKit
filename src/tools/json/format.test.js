import test from 'node:test';
import assert from 'node:assert/strict';
import { formatJson } from './format.js';

test('format and compact change only whitespace outside strings', () => {
  const raw = String.raw` { "id":9007199254740993, "id":-0, "exponent":1e+400, "string":"a, } \" \\ 🙂" }`;
  const result = formatJson(raw);
  assert.ok(result.includes('9007199254740993'));
  assert.equal(formatJson(result, ''), String.raw`{"id":9007199254740993,"id":-0,"exponent":1e+400,"string":"a, } \" \\ 🙂"}`);
});
test('indentation respects nested containers, primitives and invalid input', () => {
  assert.equal(formatJson('{"a":[{}, [], true, null]}', '\t'), '{\n\t"a": [\n\t\t{},\n\t\t[],\n\t\ttrue,\n\t\tnull\n\t]\n}');
  assert.equal(formatJson(' null '), 'null');
  assert.throws(() => formatJson('{"a":1,}'), SyntaxError);
});
