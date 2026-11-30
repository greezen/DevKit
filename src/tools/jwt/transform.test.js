import test from 'node:test';
import assert from 'node:assert/strict';
import { createHmac } from 'node:crypto';
import { decodeJwt, signJwt, verifyJwt } from './transform.js';

test('signed JWTs preserve payload literals and interoperate with independent HMACs', async () => {
  const secret = '🔑开发用 key with spaces ';
  const json = '{"sub":"开发者","id":9007199254740993}';
  for (const algorithm of ['HS256', 'HS384', 'HS512']) {
    const token = await signJwt(json, algorithm, secret);
    const [header, payload, signature] = token.split('.');
    const expected = createHmac('sha' + algorithm.slice(2), secret).update(header + '.' + payload).digest('base64url');
    assert.equal(signature, expected);
    assert.equal(decodeJwt(token).payloadText, json);
    assert.equal(await verifyJwt(token, algorithm, secret), true);
    assert.equal(await verifyJwt(token, algorithm, secret.trim()), false);
    assert.equal(await verifyJwt(header + '.' + Buffer.from('{}').toString('base64url') + '.' + signature, algorithm, secret), false);
  }
});

test('JWT inspection is independent of verification; algorithm and crit are checked', async () => {
  function compact(header, payload) {
    return [header, payload].map((value) => Buffer.from(JSON.stringify(value)).toString('base64url')).join('.') + '.';
  }
  const unsigned = compact({ alg: 'none' }, { sub: 'unverified' });
  assert.equal(decodeJwt(unsigned).payload.sub, 'unverified');
  await assert.rejects(verifyJwt(unsigned, 'HS256', 'key'), /不符/);
  await assert.rejects(verifyJwt(compact({ alg: 'HS256', crit: ['extension'] }, {}), 'HS256', 'key'), /crit/);
  assert.throws(() => decodeJwt(compact({ alg: 'HS256', b64: false }, {})));
  assert.throws(() => decodeJwt('abc.def'));
  assert.throws(() => decodeJwt(compact({ alg: 'HS256' }, [])), /Payload/);
  await assert.rejects(signJwt('[]', 'HS256', 'key'), /Payload/);
  await assert.rejects(signJwt('{}', 'HS256', ''), /密钥/);
});
