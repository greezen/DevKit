import test from 'node:test';
import assert from 'node:assert/strict';
import { fromDateText, fromTimestamp, describeDate } from './transform.js';

test('date converts units, ISO offsets, year zero and dates before the epoch', () => {
  assert.equal(fromTimestamp('0', 's').toISOString(), '1970-01-01T00:00:00.000Z');
  assert.equal(fromTimestamp('-1', 's').getTime(), -1000);
  assert.equal(fromDateText('1970-01-01T08:00:00.001+08:00', 'local').getTime(), 1);
  assert.equal(fromDateText('1969-12-31 19:00:00-05:00', 'utc').getTime(), 0);
  assert.equal(fromDateText('0000-02-29', 'utc').toISOString(), '0000-02-29T00:00:00.000Z');
  assert.equal(fromDateText('2024-02-29 23:59:59.1', 'utc').toISOString(), '2024-02-29T23:59:59.100Z');
  assert.equal(fromDateText('2024-02-29 12:05', 'local').getTime(), new Date(2024, 1, 29, 12, 5).getTime());
  assert.match(describeDate(fromTimestamp('-1', 'ms')), /Unix 秒\s+-1\n/);
});

test('date rejects normalization, ambiguous text, false integer input and invalid offsets', () => {
  for (const text of [' ', '123.5', '1e2', '8640000000000001']) assert.throws(() => fromTimestamp(text, 'ms'));
  for (const text of ['31/12/24', '2025-02-29', '2024-02-30', '2024-01-01 24:00', '2025-01-01T00:00+08:60', '2025-01-01T00:00+24:00']) {
    assert.throws(() => fromDateText(text, 'utc'));
  }
});
