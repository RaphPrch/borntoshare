// The reports of the Content-Security-Policy: both formats read, addresses without their query, bodies and
// throughput limited.
import assert from 'node:assert/strict';
import { POST } from './+server.ts';

const lines: string[] = [];
for (const name of ['log', 'info', 'warn', 'error', 'debug'] as const) {
  console[name] = (...args: unknown[]) => void lines.push(args.map((a) => (typeof a === 'string' ? a : JSON.stringify(a))).join(' '));
}

const post = (body: string, headers: Record<string, string> = {}) =>
  (POST as (e: unknown) => Promise<Response>)({
    request: new Request('http://b2s.test/csp-report', { method: 'POST', body, headers: { 'content-type': 'application/csp-report', ...headers } })
  });

// Former format: logged, the query of the page dropped
let res = await post(JSON.stringify({ 'csp-report': {
  'document-uri': 'https://b2s.test/storage-roots?token=SECRET', 'violated-directive': 'style-src-elem',
  'effective-directive': 'style-src-elem', 'blocked-uri': 'inline', disposition: 'report'
} }));
assert.equal(res.status, 204);
let logged = lines.join('\n');
assert.ok(logged.includes('CSP violation'), 'the violation is logged');
assert.ok(logged.includes('style-src-elem'), 'with its directive');
assert.ok(!logged.includes('SECRET'), 'never the query of an address');

// Reporting API: only the csp-violation entries
lines.length = 0;
res = await post(JSON.stringify([
  { type: 'csp-violation', body: { documentURL: 'https://b2s.test/five-s', effectiveDirective: 'script-src-elem', blockedURL: 'https://evil.test/x.js?k=1' } },
  { type: 'deprecation', body: { id: 'x' } }
]), { 'content-type': 'application/reports+json' });
assert.equal(res.status, 204);
logged = lines.join('\n');
assert.ok(logged.includes('https://evil.test/x.js') && !logged.includes('k=1'));
assert.equal(lines.filter((line) => line.includes('CSP violation')).length, 1);

// Not JSON, too big
assert.equal((await post('not json')).status, 400);
assert.equal((await post('{}', { 'content-length': String(64 * 1024) })).status, 413);

// At most 60 logged a minute
lines.length = 0;
for (let i = 0; i < 70; i += 1) await post(JSON.stringify({ 'csp-report': { 'violated-directive': 'img-src', 'blocked-uri': 'data' } }));
assert.ok(lines.filter((line) => line.includes('CSP violation')).length <= 60);

process.stdout.write('csp-report: OK\n');
