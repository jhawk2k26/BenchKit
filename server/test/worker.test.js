// Runs the real Worker in local workerd (wrangler's test harness): D1, the rate-limit
// binding's local simulation, vars and the secret, from wrangler.jsonc.
import { after, before, beforeEach, describe, test } from 'node:test';
import assert from 'node:assert/strict';
import { createTestHarness } from 'wrangler';
import { here, make } from './helpers.js';

const TOKEN = 't'.repeat(48);
let server;
let ipCounter = 0;

function start(vars = {}) {
  return createTestHarness({ workers: [{ configPath: here('../wrangler.jsonc'), vars, secrets: { EXPORT_TOKEN: TOKEN } }] });
}

// Each call gets its own client IP unless one is given, so the rate limiter only bites where a test wants it.
function post(body, { ip, type = 'application/json; charset=utf-8', raw } = {}) {
  ipCounter += 1;
  return server.fetch('http://share.test/v1/results', {
    method: 'POST',
    headers: { 'content-type': type, 'cf-connecting-ip': ip ?? `203.0.113.${ipCounter % 250}`, 'user-agent': 'BenchKit/2.0.0' },
    body: raw ?? JSON.stringify(body),
  });
}
const auth = (t = TOKEN) => ({ authorization: `Bearer ${t}`, 'cf-connecting-ip': `198.51.100.${(ipCounter += 1) % 250}` });
const db = async () => (await server.getWorker().getEnv()).DB;

describe('share Worker', () => {
  before(async () => { server = start(); await server.listen(); });
  after(async () => { await server.close(); });
  beforeEach(async () => { await server.reset(); await server.getWorker().applyD1Migrations('DB'); });

  test('accepts a valid result (201) and stores it pending, with no IP or user agent', async () => {
    const s = make();
    const r = await post(s, { ip: '203.0.113.77' });
    assert.equal(r.status, 201);
    assert.deepEqual(await r.json(), { ok: true, submissionId: s.submissionId, status: 'pending' });
    const row = await (await db()).prepare('SELECT * FROM submissions').first();
    assert.deepEqual(Object.keys(row).sort(), ['body', 'exported_day', 'received_day', 'status', 'submission_id']);
    assert.equal(row.status, 'pending');
    assert.deepEqual(JSON.parse(row.body), s);
    assert.ok(!JSON.stringify(row).includes('203.0.113.77'));
    assert.ok(!JSON.stringify(row).includes('BenchKit/2.0.0'));
  });

  test('drops duplicates with 409', async () => {
    const s = make();
    assert.equal((await post(s)).status, 201);
    const r = await post(s);
    assert.equal(r.status, 409);
    assert.match((await r.json()).error, /Already/);
  });

  test('rejects junk with 4xx and a readable error', async () => {
    const cases = [
      [await post(null, { raw: '{not json' }), 400, /JSON/],
      [await post(null, { raw: '\xff\xfe' }), 400, /JSON/],
      [await post(make((s) => { s.notes = 'x'; })), 400, /schema.*notes/],
      [await post(make((s) => { s.hardware.cpuName = 'me@example.com'; })), 400, /e-mail/],
      [await post(make((s) => { s.runDate = '2099-01-01'; })), 400, /future/],
      [await post(make(), { type: 'text/plain' }), 415, /Content-Type/],
      [await post(null, { raw: `{"pad":"${'x'.repeat(70000)}"}` }), 413, /bytes/],
    ];
    for (const [r, code, msg] of cases) {
      assert.equal(r.status, code);
      assert.match((await r.json()).error, msg);
    }
    const n = await (await db()).prepare('SELECT COUNT(*) AS n FROM submissions').first();
    assert.equal(n.n, 0);
  });

  test('rate-limits one IP at 10 calls a minute with 429 and Retry-After', async () => {
    const codes = [];
    for (let i = 0; i < 12; i += 1) codes.push((await post(make(), { ip: '192.0.2.9' })).status);
    assert.deepEqual(codes.slice(0, 10), Array(10).fill(201));
    assert.deepEqual(codes.slice(10), [429, 429]);
    const r = await post(make(), { ip: '192.0.2.9' });
    assert.equal(r.headers.get('retry-after'), '60');
    assert.equal((await post(make(), { ip: '192.0.2.10' })).status, 201);
  });

  test('unknown paths are 404, wrong methods 405', async () => {
    assert.equal((await server.fetch('http://share.test/nope')).status, 404);
    const r = await server.fetch('http://share.test/v1/results');
    assert.equal(r.status, 405);
    assert.equal(r.headers.get('allow'), 'POST');
    assert.equal((await server.fetch('http://share.test/health')).status, 200);
  });

  test('export needs the token; it lists pending rows and ack clears their JSON', async () => {
    const a = make();
    const b = make();
    await post(a);
    await post(b);
    assert.equal((await server.fetch('http://share.test/v1/export')).status, 401);
    assert.equal((await server.fetch('http://share.test/v1/export', { headers: auth('wrong'.repeat(10)) })).status, 401);

    const r = await server.fetch('http://share.test/v1/export?limit=1', { headers: auth() });
    assert.equal(r.status, 200);
    const page = await r.json();
    assert.equal(page.count, 1);
    assert.equal(page.pending, 2);
    assert.deepEqual(Object.keys(page.items[0]).sort(), ['receivedDay', 'result', 'submissionId']);

    const all = await (await server.fetch('http://share.test/v1/export', { headers: auth() })).json();
    const ids = all.items.map((i) => i.submissionId).sort();
    assert.deepEqual(ids, [a.submissionId, b.submissionId].sort());

    const bad = await server.fetch('http://share.test/v1/export/ack', { method: 'POST', headers: auth(), body: '{"ids":["x"]}' });
    assert.equal(bad.status, 400);
    const ok = await server.fetch('http://share.test/v1/export/ack', { method: 'POST', headers: auth(), body: JSON.stringify({ ids: [a.submissionId] }) });
    assert.deepEqual(await ok.json(), { ok: true, acked: 1 });

    const left = await (await server.fetch('http://share.test/v1/export', { headers: auth() })).json();
    assert.deepEqual(left.items.map((i) => i.submissionId), [b.submissionId]);
    const row = await (await db()).prepare('SELECT status, body FROM submissions WHERE submission_id = ?').bind(a.submissionId).first();
    assert.deepEqual(row, { status: 'exported', body: null });
    // An exported result sent again is still a duplicate, not a new pending row.
    assert.equal((await post(a)).status, 409);
  });
});

describe('daily cap', () => {
  before(async () => { server = start({ DAILY_CAP: '2' }); await server.listen(); await server.getWorker().applyD1Migrations('DB'); });
  after(async () => { await server.close(); });

  test('the global cap answers 429 with Retry-After until UTC midnight', async () => {
    assert.equal((await post(make())).status, 201);
    assert.equal((await post(make())).status, 201);
    const r = await post(make());
    assert.equal(r.status, 429);
    assert.match((await r.json()).error, /full for today/);
    const wait = Number(r.headers.get('retry-after'));
    assert.ok(wait >= 1 && wait <= 86400, String(wait));
  });
});

describe('export without a configured token', () => {
  before(async () => {
    server = createTestHarness({ workers: [{ configPath: here('../wrangler.jsonc') }] });
    await server.listen();
  });
  after(async () => { await server.close(); });

  test('stays off (503) even with a guessed token', async () => {
    const r = await server.fetch('http://share.test/v1/export', { headers: { authorization: 'Bearer ' } });
    assert.equal(r.status, 503);
  });
});
