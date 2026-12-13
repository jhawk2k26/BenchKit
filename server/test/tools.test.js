import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pullPending, prBody } from '../tools/pull-pending.mjs';
import { ack } from '../tools/ack.mjs';
import { buildBaselines, quantile, readResults, renderHtml } from '../tools/build-baselines.mjs';
import { make } from './helpers.js';

const tmp = () => mkdtempSync(join(tmpdir(), 'bk-'));
const reply = (status, body) => new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } });

test('pull writes valid results by day, refuses bad ones, skips ones already in the dataset', async () => {
  const dir = tmp();
  const good = make();
  const old = make();
  mkdirSync(join(dir, '2026-12-01'));
  writeFileSync(join(dir, '2026-12-01', `${old.submissionId}.json`), '{}');
  const leaky = make((s) => { s.hardware.cpuName = 'me@example.com'; });
  const extra = make((s) => { s.notes = 'x'; });
  const items = [good, old, leaky, extra].map((r) => ({ submissionId: r.submissionId, receivedDay: '2026-12-13', result: r }));
  items.push({ submissionId: 'not-an-id', receivedDay: '2026-12-13', result: {} });
  let asked;
  const out = await pullPending({
    baseUrl: 'https://share.test', token: 'tok', resultsDir: dir,
    fetchImpl: async (url, init) => { asked = { url: String(url), auth: init.headers.authorization }; return reply(200, { count: items.length, pending: 9, items }); },
  });
  assert.equal(asked.url, 'https://share.test/v1/export?limit=500');
  assert.equal(asked.auth, 'Bearer tok');
  assert.deepEqual(out.written.map((w) => w.submissionId), [good.submissionId]);
  assert.deepEqual(out.rejected.map((r) => r.reason), ['already in the dataset', 'looks like an e-mail address', 'schema: /: unexpected field notes']);
  assert.deepEqual(out.ids, [good.submissionId, old.submissionId, leaky.submissionId, extra.submissionId]);
  assert.deepEqual(JSON.parse(readFileSync(join(dir, '2026-12-13', `${good.submissionId}.json`), 'utf8')), good);
  assert.deepEqual(readdirSync(join(dir, '2026-12-13')), [`${good.submissionId}.json`]);

  const body = prBody(out.written, out.rejected, out.pending, '2026-12-13');
  assert.match(body, /New results: 1\. Refused here: 3\. Still pending on the server: 5/);
  assert.match(body, /\| intel-raptor-lake \| quick \| Pass \| 13th Gen Intel\(R\) Core\(TM\) i9-13900K \|/);
  assert.ok(!body.includes('me@example.com'));
});

test('pull fails loudly when the export does', async () => {
  await assert.rejects(pullPending({ baseUrl: 'https://share.test', token: 'x', resultsDir: tmp(), fetchImpl: async () => reply(401, { error: 'Bad' }) }), /401/);
});

test('ack posts ids in chunks of 500 and sums the answers', async () => {
  const ids = Array.from({ length: 1201 }, (_, i) => i.toString(16).padStart(32, '0'));
  const sizes = [];
  const n = await ack({ baseUrl: 'https://share.test', token: 't', ids, fetchImpl: async (url, init) => { sizes.push(JSON.parse(init.body).ids.length); return reply(200, { ok: true, acked: 2 }); } });
  assert.deepEqual(sizes, [500, 500, 201]);
  assert.equal(n, 6);
});

test('quantile matches linear interpolation', () => {
  assert.equal(quantile([1, 2, 3, 4], 0.5), 2.5);
  assert.equal(quantile([1, 2, 3, 4, 5], 0.25), 2);
  assert.equal(quantile([10], 0.75), 10);
  assert.equal(quantile([], 0.5), null);
});

test('baselines: n >= 5 only, passed runs of unchanged recipes, per class/recipe/step', () => {
  const cb = [8000, 8200, 8400, 8600, 8800];
  const results = cb.map((v) => make((s) => { s.steps[1].score.value = v; }));
  results.push(make((s) => { s.status = 'Fail'; s.steps[1].score.value = 1; }));
  results.push(make((s) => { s.recipe.overridden = true; s.steps[1].score.value = 1; }));
  results.push(make((s) => { s.steps[1].status = 'Fail'; s.steps[1].score.value = 1; }));
  const b = buildBaselines(results, '2026-12-13T00:00:00Z');
  assert.equal(b.resultsCounted, 6);
  const g = b.baselines.find((x) => x.step === 'cb-multi');
  assert.deepEqual(
    { n: g.n, median: g.median, p25: g.p25, p75: g.p75, iqr: g.iqr, unit: g.unit, hib: g.higherIsBetter },
    { n: 5, median: 8400, p25: 8200, p75: 8600, iqr: 400, unit: 'pts', hib: true },
  );
  const yc = b.baselines.find((x) => x.step === 'ycruncher');
  assert.equal(yc.n, 6);
  assert.equal(yc.higherIsBetter, false);
  assert.equal(b.baselines.find((x) => x.step === 'idle'), undefined); // no score

  const few = buildBaselines(results.slice(0, 4));
  assert.deepEqual(few.baselines, []);
  assert.deepEqual(few.waiting.map((w) => [w.step, w.n]), [['cb-multi', 4], ['ycruncher', 4]]);
});

test('readResults skips junk and duplicate files; the HTML escapes text', () => {
  const dir = tmp();
  mkdirSync(join(dir, '2026-12-13'));
  const a = make();
  writeFileSync(join(dir, '2026-12-13', `${a.submissionId}.json`), JSON.stringify(a));
  writeFileSync(join(dir, '2026-12-13', 'copy.json'), JSON.stringify(a));
  writeFileSync(join(dir, '2026-12-13', 'bad.json'), '{');
  writeFileSync(join(dir, '2026-12-13', 'tag.json'), JSON.stringify(make((s) => { s.class.id = 'x<script>'; })));
  const { results, skipped } = readResults(dir);
  assert.equal(results.length, 1);
  assert.equal(skipped.length, 3);
  const b = buildBaselines(Array(5).fill(a));
  b.baselines[0].class = 'x<script>';
  const html = renderHtml(b);
  assert.ok(html.includes('x&lt;script&gt;'));
  assert.ok(!html.includes('<script>'));
});
