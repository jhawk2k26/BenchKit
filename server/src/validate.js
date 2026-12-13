// A small JSON Schema (draft-07) checker for exactly the keywords that
// schema/share.schema.json uses. No eval or code generation (Workers forbid it),
// no dependencies, shared by the Worker and the GitHub Action scripts.
// compileSchema() throws on any keyword it does not know, so a schema change that
// needs more support fails loudly in the tests instead of being skipped silently.

const ANNOTATIONS = new Set(['$schema', '$id', 'title', 'description', 'definitions']);
const KEYWORDS = new Set([
  'type', 'properties', 'required', 'additionalProperties', 'propertyNames', 'items', 'maxItems',
  'enum', 'const', 'pattern', 'maxLength', 'minimum', 'anyOf', '$ref',
]);

function walk(node, path, patterns) {
  if (typeof node !== 'object' || node === null || Array.isArray(node)) {
    throw new Error(`schema: ${path} is not a schema object`);
  }
  for (const [k, v] of Object.entries(node)) {
    if (ANNOTATIONS.has(k)) {
      if (k === 'definitions') for (const [dk, dv] of Object.entries(v)) walk(dv, `${path}/definitions/${dk}`, patterns);
      continue;
    }
    if (!KEYWORDS.has(k)) throw new Error(`schema: unsupported keyword "${k}" at ${path}`);
    if (k === 'properties') for (const [pk, pv] of Object.entries(v)) walk(pv, `${path}/properties/${pk}`, patterns);
    if (k === 'additionalProperties' && typeof v === 'object') walk(v, `${path}/additionalProperties`, patterns);
    if (k === 'propertyNames' || k === 'items') walk(v, `${path}/${k}`, patterns);
    if (k === 'anyOf') v.forEach((s, i) => walk(s, `${path}/anyOf/${i}`, patterns));
    if (k === 'pattern' && !patterns.has(v)) patterns.set(v, new RegExp(v));
    if (k === '$ref' && !/^#\/definitions\/[A-Za-z0-9_]+$/.test(v)) throw new Error(`schema: only local #/definitions refs are supported (${v})`);
  }
}

export function compileSchema(schema) {
  const patterns = new Map();
  walk(schema, '#', patterns);
  return { root: schema, patterns };
}

function typeOk(value, type) {
  switch (type) {
    case 'null': return value === null;
    case 'boolean': return typeof value === 'boolean';
    case 'string': return typeof value === 'string';
    case 'number': return typeof value === 'number' && Number.isFinite(value);
    case 'integer': return Number.isInteger(value);
    case 'array': return Array.isArray(value);
    case 'object': return typeof value === 'object' && value !== null && !Array.isArray(value);
    default: throw new Error(`schema: unknown type ${type}`);
  }
}

function check(c, s, value, path, errors) {
  if (errors.length >= 10) return;
  const fail = (msg) => errors.push(`${path || '/'}: ${msg}`);
  if (s.$ref) {
    const name = s.$ref.slice('#/definitions/'.length);
    const target = c.root.definitions && c.root.definitions[name];
    if (!target) throw new Error(`schema: missing definition ${name}`);
    check(c, target, value, path, errors);
  }
  if (s.type !== undefined) {
    const types = Array.isArray(s.type) ? s.type : [s.type];
    if (!types.some((t) => typeOk(value, t))) return fail(`must be ${types.join(' or ')}`);
  }
  if ('const' in s && value !== s.const) fail(`must be ${JSON.stringify(s.const)}`);
  if (s.enum && !s.enum.includes(value)) fail(`must be one of ${s.enum.join(', ')}`);
  if (typeof value === 'string') {
    if (s.maxLength !== undefined && [...value].length > s.maxLength) fail(`longer than ${s.maxLength}`);
    if (s.pattern !== undefined && !c.patterns.get(s.pattern).test(value)) fail('has characters or a shape that is not allowed');
  }
  if (typeof value === 'number' && s.minimum !== undefined && value < s.minimum) fail(`below ${s.minimum}`);
  if (Array.isArray(value)) {
    if (s.maxItems !== undefined && value.length > s.maxItems) fail(`more than ${s.maxItems} items`);
    if (s.items) value.forEach((v, i) => check(c, s.items, v, `${path}/${i}`, errors));
  }
  if (typeOk(value, 'object')) {
    for (const r of s.required || []) if (!Object.prototype.hasOwnProperty.call(value, r)) fail(`missing ${r}`);
    for (const [k, v] of Object.entries(value)) {
      if (s.propertyNames) check(c, s.propertyNames, k, `${path}/${k}(name)`, errors);
      if (s.properties && Object.prototype.hasOwnProperty.call(s.properties, k)) check(c, s.properties[k], v, `${path}/${k}`, errors);
      else if (s.additionalProperties === false) fail(`unexpected field ${k}`);
      else if (typeof s.additionalProperties === 'object') check(c, s.additionalProperties, v, `${path}/${k}`, errors);
    }
  }
  if (s.anyOf) {
    const ok = s.anyOf.some((sub) => { const e = []; check(c, sub, value, path, e); return e.length === 0; });
    if (!ok) fail('matches none of the allowed shapes');
  }
}

// Returns an array of error strings (at most 10); empty means valid.
export function validate(compiled, value) {
  const errors = [];
  check(compiled, compiled.root, value, '', errors);
  return errors;
}

// Second guard, like the client's: refuse text that looks like it carries something
// personal even though the schema's character rules allow it.
const LEAKS = [
  ['an e-mail address', /[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/],
  ['an IPv4 address', /\b(?:\d{1,3}\.){3}\d{1,3}\b/],
  ['an IPv6 address', /\b(?:[0-9A-Fa-f]{1,4}:){3,7}[0-9A-Fa-f]{1,4}\b|::(?:[0-9A-Fa-f]{1,4}:?){1,6}/],
  ['a MAC address', /\b[0-9A-Fa-f]{2}(?:[:-][0-9A-Fa-f]{2}){5}\b/],
  ['a file path', /\b[A-Za-z]:[\\/]|\\\\[A-Za-z0-9]|(?:^|[\s"'])\/(?:home|Users|mnt|var|tmp)\//],
  ['a product key', /\b[A-Z0-9]{5}(?:-[A-Z0-9]{5}){4}\b/],
  ['a URL', /\b(?:https?|ftp|file):\/\//i],
];

export function findLeak(value) {
  const stack = [value];
  while (stack.length) {
    const v = stack.pop();
    if (typeof v === 'string') {
      for (const [what, re] of LEAKS) if (re.test(v)) return what;
    } else if (v && typeof v === 'object') {
      for (const [k, x] of Object.entries(v)) { stack.push(k); stack.push(x); }
    }
  }
  return null;
}
