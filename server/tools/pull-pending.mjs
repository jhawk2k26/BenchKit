#!/usr/bin/env node
// Daily moderation pull (.github/workflows/share-pull.yml). Fetches pending results from
// the Worker's export route, checks each again against schema/share.schema.json, and
// writes dataset/results/<receivedDay>/<submissionId>.json for the pull request.
// Writes the ids it handled (valid or not) to --ids so ack.mjs can mark them exported,
// and a pull-request body to --body. Needs BENCHKIT_SHARE_BASE_URL and BENCHKIT_EXPORT_TOKEN.
import { existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { compileSchema, findLeak, validate } from '../src/validate.js';

const repoRoot = resolve(dirname(fileURLToPath(import.meta.url)), '../..');
const ID = /^[0-9a-f]{32}$/;
const DAY = /^\d{4}-\d{2}-\d{2}$/;

export function knownIds(resultsDir) {
  const ids = new Set();
  if (!existsSync(resultsDir)) return ids;
  for (const day of readdirSync(resultsDir)) {
    const p = join(resultsDir, day);
    if (!DAY.test(day)) continue;
    for (const f of readdirSync(p)) if (/^[0-9a-f]{32}\.json$/.test(f)) ids.add(f.slice(0, 32));
  }
  return ids;
}

const cell = (v) => String(v ?? '').replace(/[|\r\n<>@`*_[\]]/g, ' ').slice(0, 60);

export function prBody(written, rejected, pending, day) {
  const lines = [
    `Shared BenchKit results pulled from the share server on ${day}.`,
    '',
    'Merging publishes them to the public dataset and rebuilds `baselines.json`. Close the PR (or delete files from it) to drop results. Every file already passed the share schema and the personal-data guard twice (server and this job); still eyeball the names and scores for junk.',
    '',
    `New results: ${written.length}. Refused here: ${rejected.length}.${pending > written.length + rejected.length ? ` Still pending on the server: ${pending - written.length - rejected.length} (next run).` : ''}`,
    '',
  ];
  if (written.length) {
    lines.push('| Class | Recipe | Status | CPU | GPU | Scores |', '| --- | --- | --- | --- | --- | --- |');
    for (const { result: r } of written) {
      const scores = r.steps.filter((s) => s.score).map((s) => `${s.id} ${s.score.value} ${s.score.unit}`).join(', ');
      lines.push(`| ${cell(r.class.id)} | ${cell(r.recipe.id)}${r.recipe.overridden ? ' (changed)' : ''} | ${cell(r.status)} | ${cell(r.hardware.cpuName)} | ${cell(r.hardware.gpus[0]?.name)} | ${cell(scores)} |`);
    }
  }
  if (rejected.length) {
    lines.push('', 'Refused (not in this PR, marked done on the server):', '');
    for (const x of rejected) lines.push(`- \`${x.submissionId}\`: ${cell(x.reason)}`);
  }
  return `${lines.join('\n')}\n`;
}

export async function pullPending({ baseUrl, token, resultsDir, fetchImpl = fetch, limit = 500, schemaPath = join(repoRoot, 'schema/share.schema.json') }) {
  const compiled = compileSchema(JSON.parse(readFileSync(schemaPath, 'utf8')));
  const url = new URL('/v1/export', baseUrl);
  url.searchParams.set('limit', String(limit));
  const res = await fetchImpl(url, { headers: { authorization: `Bearer ${token}`, 'user-agent': 'BenchKit-share-pull' } });
  if (res.status !== 200) throw new Error(`export answered ${res.status}: ${(await res.text()).slice(0, 200)}`);
  const page = await res.json();
  const known = knownIds(resultsDir);
  const written = [];
  const rejected = [];
  const ids = [];
  for (const item of page.items ?? []) {
    const id = item.submissionId;
    if (typeof id !== 'string' || !ID.test(id)) continue; // cannot even ack it; ignore
    ids.push(id);
    let reason = null;
    if (!DAY.test(item.receivedDay ?? '')) reason = 'bad receivedDay';
    else if (item.result?.submissionId !== id) reason = 'id does not match the JSON';
    else {
      const errors = validate(compiled, item.result);
      if (errors.length) reason = `schema: ${errors[0]}`;
      else if (findLeak(item.result)) reason = `looks like ${findLeak(item.result)}`;
      else if (known.has(id)) reason = 'already in the dataset';
    }
    if (reason) { rejected.push({ submissionId: id, reason }); continue; }
    const dir = join(resultsDir, item.receivedDay);
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, `${id}.json`), `${JSON.stringify(item.result, null, 2)}\n`);
    known.add(id);
    written.push({ submissionId: id, receivedDay: item.receivedDay, result: item.result });
  }
  return { written, rejected, ids, pending: page.pending ?? ids.length };
}

function arg(name, fallback) {
  const i = process.argv.indexOf(`--${name}`);
  return i > 0 ? process.argv[i + 1] : fallback;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const baseUrl = process.env.BENCHKIT_SHARE_BASE_URL;
  const token = process.env.BENCHKIT_EXPORT_TOKEN;
  if (!baseUrl || !token) {
    console.log('::notice::BENCHKIT_SHARE_BASE_URL or BENCHKIT_EXPORT_TOKEN is not set; nothing to pull.');
    process.exit(0);
  }
  const resultsDir = resolve(arg('results', join(repoRoot, 'dataset/results')));
  const out = await pullPending({ baseUrl, token, resultsDir });
  const day = new Date().toISOString().slice(0, 10);
  writeFileSync(arg('ids', 'share-ids.json'), JSON.stringify({ ids: out.ids }));
  writeFileSync(arg('body', 'share-pr-body.md'), prBody(out.written, out.rejected, out.pending, day));
  console.log(`pulled ${out.ids.length}: ${out.written.length} new, ${out.rejected.length} refused, ${out.pending} pending on the server`);
  if (process.env.GITHUB_OUTPUT) {
    writeFileSync(process.env.GITHUB_OUTPUT, `pulled=${out.ids.length}\nwritten=${out.written.length}\nday=${day}\n`, { flag: 'a' });
  }
}
