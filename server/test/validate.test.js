import { test } from 'node:test';
import assert from 'node:assert/strict';
import { compileSchema, validate, findLeak } from '../src/validate.js';
import { sample, schema } from './helpers.js';

const c = compileSchema(schema());
const errs = (mutate) => { const s = sample(); mutate(s); return validate(c, s); };

test('the real client output (ConvertTo-BenchKitShare) is valid', () => {
  assert.deepEqual(validate(c, sample()), []);
  assert.equal(findLeak(sample()), null);
});

test('rejects unknown fields anywhere', () => {
  assert.match(errs((s) => { s.notes = 'hi'; }).join(), /unexpected field notes/);
  assert.match(errs((s) => { s.hardware.serialNumber = 'x'; }).join(), /unexpected field serialNumber/);
  assert.match(errs((s) => { s.steps[1].message = 'x'; }).join(), /unexpected field message/);
});

test('rejects wrong types, enums, ids, lengths and characters', () => {
  assert.notDeepEqual(errs((s) => { s.shareSchemaVersion = 2; }), []);
  assert.notDeepEqual(errs((s) => { s.status = 'Aborted'; }), []);
  assert.notDeepEqual(errs((s) => { s.submissionId = 'ABC'; }), []);
  assert.notDeepEqual(errs((s) => { s.hardware.cpuName = 'x'.repeat(97); }), []);
  assert.notDeepEqual(errs((s) => { s.hardware.cpuName = 'Ryzen \u00e9'; }), []);
  assert.notDeepEqual(errs((s) => { s.whea.count = 1.5; }), []);
  assert.notDeepEqual(errs((s) => { s.whea.count = -1; }), []);
  assert.notDeepEqual(errs((s) => { s.runDate = '2026-12-13T10:00:00Z'; }), []);
  assert.notDeepEqual(errs((s) => { s.steps = Array(65).fill(s.steps[0]); }), []);
  assert.notDeepEqual(errs((s) => { delete s.whea; }), []);
  assert.notDeepEqual(errs((s) => { s.steps[1].settings['bad key'] = 1; }), []);
  assert.notDeepEqual(errs((s) => { s.steps[1].settings.x = { nested: 1 }; }), []);
  assert.notDeepEqual(errs((s) => { s.steps[1].score.value = '8000'; }), []);
});

test('accepts the nullable and optional shapes', () => {
  assert.deepEqual(errs((s) => { s.background = null; s.runDate = null; s.sensors = {}; s.steps[1].settings.list = ['a', 'b']; }), []);
});

test('an unsupported schema keyword fails loudly', () => {
  assert.throws(() => compileSchema({ type: 'object', oneOf: [] }), /unsupported keyword "oneOf"/);
  assert.throws(() => compileSchema({ $ref: 'http://x/y' }), /local/);
});

test('second guard catches personal data the character rules allow', () => {
  const cases = [
    ['me@example.com', /e-mail/], ['host 192.168.1.20', /IPv4/], ['fe80:0:0:0:1:2:3:4', /IPv6/],
    ['00-1A-2B-3C-4D-5E', /MAC/], ['C:\\Users\\bob', /path/], ['\\\\nas\\share', /path/], [' /home/bob/x', /path/],
    ['ABCDE-12345-FGHIJ-67890-KLMNO', /product key/], ['see https://x.test', /URL/],
  ];
  for (const [text, what] of cases) assert.match(String(findLeak({ a: [text] })), what, text);
  assert.equal(findLeak({ cpu: 'AMD Ryzen 9 9950X3D 16-Core Processor', v: '2.0.0', unit: 'pts' }), null);
});
