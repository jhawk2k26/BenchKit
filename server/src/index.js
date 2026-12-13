// BenchKit share endpoint (PLAN.md Phase 7): one Worker, one D1 table.
//
//   POST /v1/results        a BenchKit share JSON (schema/share.schema.json). Anyone can call it.
//   GET  /v1/export         pending rows, for the daily pull-request Action. Bearer EXPORT_TOKEN.
//   POST /v1/export/ack     {"ids": [...]} marks rows exported and drops their JSON. Bearer EXPORT_TOKEN.
//   GET  /  or /health      liveness.
//
// Answers follow the client's contract (docs/share.md): 201 accepted, 409 duplicate,
// 429 / 5xx try later, other 4xx rejected for good, always JSON with an "error" text.
// The caller's IP is used, hashed, only as the rate-limit key. It is never stored or logged.

import shareSchema from '../../schema/share.schema.json';
import { compileSchema, validate, findLeak } from './validate.js';

const compiled = compileSchema(shareSchema);
const ID = /^[0-9a-f]{32}$/;

function json(status, body, extra = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store', ...extra },
  });
}

const fail = (status, error, extra) => json(status, { error }, extra);

function intVar(env, name, fallback) {
  const n = Number.parseInt(env[name] ?? '', 10);
  return Number.isFinite(n) && n > 0 ? n : fallback;
}

export function utcDay(now = new Date()) {
  return now.toISOString().slice(0, 10);
}

function secondsToUtcMidnight(now = new Date()) {
  const next = Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate() + 1);
  return Math.max(1, Math.ceil((next - now.getTime()) / 1000));
}

async function sha256Hex(text) {
  const d = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

// The limiter key: a hash of the client IP, so not even the rate-limit service sees it raw.
async function limited(env, request, scope) {
  if (!env.SUBMIT_LIMITER) return false;
  const ip = request.headers.get('cf-connecting-ip') || 'unknown';
  const { success } = await env.SUBMIT_LIMITER.limit({ key: `${scope}:${await sha256Hex(ip)}` });
  return !success;
}

// Reads at most maxBytes of the body; returns null when it is bigger.
async function readCapped(request, maxBytes) {
  if (!request.body) return new Uint8Array(0);
  const reader = request.body.getReader();
  const chunks = [];
  let size = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > maxBytes) { await reader.cancel(); return null; }
    chunks.push(value);
  }
  const out = new Uint8Array(size);
  let at = 0;
  for (const c of chunks) { out.set(c, at); at += c.byteLength; }
  return out;
}

async function submit(request, env) {
  const type = (request.headers.get('content-type') || '').toLowerCase();
  if (!type.startsWith('application/json')) return fail(415, 'Send the JSON with Content-Type: application/json.');
  if (await limited(env, request, 'submit')) return fail(429, 'Too many submissions from here. Try again in a minute.', { 'retry-after': '60' });

  const maxBytes = intVar(env, 'MAX_BYTES', 65536);
  const declared = Number.parseInt(request.headers.get('content-length') || '', 10);
  if (Number.isFinite(declared) && declared > maxBytes) return fail(413, `Bigger than ${maxBytes} bytes.`);
  const bytes = await readCapped(request, maxBytes);
  if (bytes === null) return fail(413, `Bigger than ${maxBytes} bytes.`);

  let data;
  try { data = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes)); }
  catch { return fail(400, 'Not valid UTF-8 JSON.'); }

  const errors = validate(compiled, data);
  if (errors.length) return fail(400, `Does not match the share schema: ${errors.slice(0, 3).join('; ')}`);
  const leak = findLeak(data);
  if (leak) return fail(400, `Refused: a field looks like it holds ${leak}.`);
  const today = utcDay();
  if (data.runDate && data.runDate > utcDay(new Date(Date.now() + 86400000))) return fail(400, 'runDate is in the future.');

  const id = data.submissionId;
  const seen = await env.DB.prepare('SELECT 1 FROM submissions WHERE submission_id = ?').bind(id).first();
  if (seen) return fail(409, 'Already have this result.');

  const cap = intVar(env, 'DAILY_CAP', 500);
  const row = await env.DB.prepare('SELECT COUNT(*) AS n FROM submissions WHERE received_day = ?').bind(today).first();
  if ((row?.n ?? 0) >= cap) {
    return fail(429, 'The server is full for today. Your result stays in the outbox and is sent tomorrow.', { 'retry-after': String(secondsToUtcMidnight()) });
  }

  // Store the parsed-and-re-serialized JSON, so the stored text is exactly what was validated.
  const res = await env.DB.prepare(
    "INSERT OR IGNORE INTO submissions (submission_id, received_day, status, body) VALUES (?, ?, 'pending', ?)",
  ).bind(id, today, JSON.stringify(data)).run();
  if (!res.meta || res.meta.changes === 0) return fail(409, 'Already have this result.');
  return json(201, { ok: true, submissionId: id, status: 'pending' });
}

async function authorized(request, env) {
  const token = env.EXPORT_TOKEN || '';
  if (token.length < 32) return null; // not configured: export stays off
  const header = request.headers.get('authorization') || '';
  const given = header.startsWith('Bearer ') ? header.slice(7) : '';
  // Compare digests in constant time, so length and content leak nothing.
  const enc = new TextEncoder();
  const [a, b] = await Promise.all([
    crypto.subtle.digest('SHA-256', enc.encode(given)),
    crypto.subtle.digest('SHA-256', enc.encode(token)),
  ]);
  return crypto.subtle.timingSafeEqual(a, b);
}

async function exportGuard(request, env) {
  if (await limited(env, request, 'export')) return fail(429, 'Slow down.', { 'retry-after': '60' });
  const ok = await authorized(request, env);
  if (ok === null) return fail(503, 'Export is not configured (set the EXPORT_TOKEN secret).');
  if (!ok) return fail(401, 'Bad or missing token.', { 'www-authenticate': 'Bearer' });
  return null;
}

async function exportPending(request, env) {
  const denied = await exportGuard(request, env);
  if (denied) return denied;
  const limitParam = Number.parseInt(new URL(request.url).searchParams.get('limit') || '200', 10);
  const limit = Math.min(Math.max(Number.isFinite(limitParam) ? limitParam : 200, 1), 500);
  const { results } = await env.DB.prepare(
    "SELECT submission_id, received_day, body FROM submissions WHERE status = 'pending' ORDER BY received_day, submission_id LIMIT ?",
  ).bind(limit).all();
  const pending = await env.DB.prepare("SELECT COUNT(*) AS n FROM submissions WHERE status = 'pending'").first();
  const items = results.map((r) => ({ submissionId: r.submission_id, receivedDay: r.received_day, result: JSON.parse(r.body) }));
  return json(200, { count: items.length, pending: pending?.n ?? items.length, items });
}

async function ack(request, env) {
  const denied = await exportGuard(request, env);
  if (denied) return denied;
  const bytes = await readCapped(request, 65536);
  let ids;
  try { ids = JSON.parse(new TextDecoder().decode(bytes ?? new Uint8Array(0))).ids; } catch { ids = null; }
  if (!Array.isArray(ids) || ids.length === 0 || ids.length > 500 || !ids.every((x) => typeof x === 'string' && ID.test(x))) {
    return fail(400, 'Send {"ids": [...]} with 1 to 500 submission ids.');
  }
  const day = utcDay();
  const stmt = env.DB.prepare("UPDATE submissions SET status = 'exported', exported_day = ?, body = NULL WHERE submission_id = ? AND status = 'pending'");
  const out = await env.DB.batch(ids.map((id) => stmt.bind(day, id)));
  const acked = out.reduce((n, r) => n + (r.meta?.changes ?? 0), 0);
  return json(200, { ok: true, acked });
}

const ROUTES = {
  '/v1/results': { POST: submit },
  '/v1/export': { GET: exportPending },
  '/v1/export/ack': { POST: ack },
  '/': { GET: () => json(200, { service: 'benchkit-share', ok: true }) },
  '/health': { GET: () => json(200, { service: 'benchkit-share', ok: true }) },
};

export default {
  async fetch(request, env) {
    const { pathname } = new URL(request.url);
    const route = ROUTES[pathname];
    if (!route) return fail(404, 'Not found.');
    const handler = route[request.method];
    if (!handler) return fail(405, 'Method not allowed.', { allow: Object.keys(route).join(', ') });
    try {
      return await handler(request, env);
    } catch (e) {
      // No request data in the log line: just the error kind.
      console.error('benchkit-share error', e && e.name);
      return fail(503, 'Server error. Try again later.');
    }
  },
};
