#!/usr/bin/env node
// Builds the public dataset site (.github/workflows/baselines.yml) from the merged
// dataset/results/**/*.json: baselines.json (median and IQR per hardware class, recipe
// and step, published only when n >= 5) and an index.html table, into --out (_site).
// Counts only results with status Pass and an unchanged recipe, and only steps that
// passed with a score. A group whose scores disagree on unit or direction is skipped.
import { existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { compileSchema, findLeak, validate } from '../src/validate.js';

const repoRoot = resolve(dirname(fileURLToPath(import.meta.url)), '../..');
export const MIN_SAMPLES = 5;

// Linear interpolation between closest ranks (the common "type 7" quantile).
export function quantile(sorted, q) {
  if (!sorted.length) return null;
  const pos = (sorted.length - 1) * q;
  const lo = Math.floor(pos);
  const hi = Math.ceil(pos);
  return sorted[lo] + (sorted[hi] - sorted[lo]) * (pos - lo);
}

const round = (x) => (x === null ? null : Math.round(x * 100) / 100);

export function readResults(resultsDir, schemaPath = join(repoRoot, 'schema/share.schema.json')) {
  const compiled = compileSchema(JSON.parse(readFileSync(schemaPath, 'utf8')));
  const out = [];
  const seen = new Set();
  const skipped = [];
  if (!existsSync(resultsDir)) return { results: out, skipped };
  for (const day of readdirSync(resultsDir).sort()) {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(day)) continue;
    for (const f of readdirSync(join(resultsDir, day)).sort()) {
      if (!f.endsWith('.json')) continue;
      const p = join(resultsDir, day, f);
      let r;
      try { r = JSON.parse(readFileSync(p, 'utf8')); } catch { skipped.push(`${day}/${f}: not JSON`); continue; }
      if (validate(compiled, r).length || findLeak(r)) { skipped.push(`${day}/${f}: fails the share schema or guard`); continue; }
      if (seen.has(r.submissionId)) { skipped.push(`${day}/${f}: duplicate`); continue; }
      seen.add(r.submissionId);
      out.push(r);
    }
  }
  return { results: out, skipped };
}

export function buildBaselines(results, generatedAt = new Date().toISOString()) {
  const groups = new Map();
  let counted = 0;
  for (const r of results) {
    if (r.status !== 'Pass' || r.recipe.overridden) continue;
    counted += 1;
    for (const s of r.steps) {
      if (s.status !== 'Pass' || !s.score || !Number.isFinite(s.score.value)) continue;
      const key = `${r.class.id}\u0000${r.recipe.id}\u0000${s.id}`;
      if (!groups.has(key)) groups.set(key, { class: r.class.id, recipe: r.recipe.id, step: s.id, kind: s.kind, tool: s.tool ?? null, units: new Set(), dirs: new Set(), values: [], temps: [] });
      const g = groups.get(key);
      g.units.add(s.score.unit);
      g.dirs.add(s.score.higherIsBetter);
      g.values.push(s.score.value);
      if (Number.isFinite(s.peakCpuTempC)) g.temps.push(s.peakCpuTempC);
    }
  }
  const published = [];
  const waiting = [];
  for (const g of [...groups.values()].sort((a, b) => `${a.class}${a.recipe}${a.step}`.localeCompare(`${b.class}${b.recipe}${b.step}`))) {
    const n = g.values.length;
    if (g.units.size !== 1 || g.dirs.size !== 1) continue;
    if (n < MIN_SAMPLES) { waiting.push({ class: g.class, recipe: g.recipe, step: g.step, n }); continue; }
    const v = [...g.values].sort((a, b) => a - b);
    const t = [...g.temps].sort((a, b) => a - b);
    const p25 = quantile(v, 0.25);
    const p75 = quantile(v, 0.75);
    published.push({
      class: g.class, recipe: g.recipe, step: g.step, kind: g.kind, tool: g.tool,
      unit: [...g.units][0], higherIsBetter: [...g.dirs][0], n,
      median: round(quantile(v, 0.5)), p25: round(p25), p75: round(p75), iqr: round(p75 - p25),
      peakCpuTempC: t.length >= MIN_SAMPLES ? { median: round(quantile(t, 0.5)), p75: round(quantile(t, 0.75)) } : null,
    });
  }
  return { schemaVersion: 1, generatedAt, minSamples: MIN_SAMPLES, resultsTotal: results.length, resultsCounted: counted, baselines: published, waiting };
}

const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);

export function renderHtml(b) {
  const rows = b.baselines.map((x) => `<tr><td>${esc(x.class)}</td><td>${esc(x.recipe)}</td><td>${esc(x.step)}</td><td class="n">${x.median}</td><td class="n">${x.p25} to ${x.p75}</td><td>${esc(x.unit)} (${x.higherIsBetter ? 'higher' : 'lower'} is better)</td><td class="n">${x.n}</td><td class="n">${x.peakCpuTempC ? x.peakCpuTempC.median : ''}</td></tr>`).join('\n');
  const waiting = b.waiting.map((x) => `<li>${esc(x.class)} / ${esc(x.recipe)} / ${esc(x.step)}: ${x.n} of ${b.minSamples}</li>`).join('\n');
  return `<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>BenchKit baselines</title>
<style>
body{font:15px/1.5 system-ui,sans-serif;margin:2rem auto;max-width:72rem;padding:0 1rem;color:#1b1b1b;background:#fff}
@media (prefers-color-scheme:dark){body{color:#e6e6e6;background:#151515}th{background:#222!important}td,th{border-color:#333!important}}
table{border-collapse:collapse;width:100%}th,td{border-bottom:1px solid #ddd;padding:.4rem .6rem;text-align:left}th{background:#f3f3f3}
td.n{text-align:right;font-variant-numeric:tabular-nums}small{color:#777}
</style></head><body>
<h1>BenchKit baselines</h1>
<p>What normal looks like, from results people chose to share with BenchKit and the maintainer reviewed. Median and middle half (25th to 75th percentile) per hardware class, recipe and step. A group shows up once it has ${b.minSamples} passing results. Only passed runs of unchanged recipes count.</p>
<p><small>Built ${esc(b.generatedAt)} from ${b.resultsCounted} of ${b.resultsTotal} results. Machine-readable: <a href="baselines.json">baselines.json</a>.</small></p>
${b.baselines.length ? `<table><thead><tr><th>Class</th><th>Recipe</th><th>Step</th><th>Median</th><th>Middle half</th><th>Unit</th><th>n</th><th>Peak CPU &deg;C (median)</th></tr></thead><tbody>
${rows}
</tbody></table>` : '<p>No group has enough results yet.</p>'}
${waiting ? `<h2>Waiting for more results</h2><ul>\n${waiting}\n</ul>` : ''}
</body></html>
`;
}

function arg(name, fallback) {
  const i = process.argv.indexOf(`--${name}`);
  return i > 0 ? process.argv[i + 1] : fallback;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const { results, skipped } = readResults(resolve(arg('results', join(repoRoot, 'dataset/results'))));
  for (const s of skipped) console.log(`::warning::skipped ${s}`);
  const b = buildBaselines(results);
  const out = resolve(arg('out', '_site'));
  mkdirSync(out, { recursive: true });
  writeFileSync(join(out, 'baselines.json'), `${JSON.stringify(b, null, 2)}\n`);
  writeFileSync(join(out, 'index.html'), renderHtml(b));
  console.log(`${b.baselines.length} baselines from ${b.resultsCounted} counted results (${b.waiting.length} groups waiting)`);
}
