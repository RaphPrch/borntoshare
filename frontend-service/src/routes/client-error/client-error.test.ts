// The errors of a page in the browser: logged on the server, the address without its query, bodies limited.
import assert from 'node:assert/strict';
import { POST } from './+server.ts';

const lines: string[] = [];
for (const name of ['log', 'info', 'warn', 'error', 'debug'] as const) {
  console[name] = (...args: unknown[]) => void lines.push(args.map((a) => (typeof a === 'string' ? a : JSON.stringify(a))).join(' '));
}
const post = (body: string, headers: Record<string, string> = {}) =>
  (POST as (e: unknown) => Promise<Response>)({
    request: new Request('http://b2s.test/client-error', { method: 'POST', body, headers: { 'content-type': 'text/plain', ...headers } })
  });

let res = await post(JSON.stringify({ status: 500, message: 'https://svelte.dev/e/each_key_duplicate', route: '/(app)/five-s/explore/[id]',
  path: 'https://b2s.test/five-s/explore/1?token=SECRET', stack: 'Error\n at x' }));
assert.equal(res.status, 204);
const logged = lines.join('\n');
assert.ok(logged.includes('Browser error') && logged.includes('each_key_duplicate') && logged.includes('/(app)/five-s/explore/[id]'));
assert.ok(!logged.includes('SECRET'), 'never the query of an address');

assert.equal((await post('nope')).status, 400);
assert.equal((await post('{}', { 'content-length': String(64 * 1024) })).status, 413);

lines.length = 0;
for (let i = 0; i < 40; i += 1) await post(JSON.stringify({ status: 500, message: 'x' }));
assert.ok(lines.filter((line) => line.includes('Browser error')).length <= 30);
process.stdout.write('client-error: OK\n');
