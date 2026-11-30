import type { RequestHandler } from './$types';
import { logWarning } from '#lib/logging/index.ts';

/**
 * Where the browsers report what the Content-Security-Policy blocked (or would block: the report-only policy of
 * vite.config.js). Public and without session (the sign-in page reports too): small bodies only, a limited
 * number per minute, and the addresses without their query (a query may carry a token).
 */
const MAX_BYTES = 16 * 1024;
const PER_MINUTE = 60;
let windowStart = 0;
let inWindow = 0;
let dropped = 0;

type Violation = Record<string, unknown>;

/** The origin and path of an address; the keywords of the browser (inline, eval…) as they are. */
function withoutQuery(value: unknown): string | null {
  const text = String(value ?? '').trim();
  if (!text) return null;
  try {
    const url = new URL(text);
    return `${url.origin}${url.pathname}`.slice(0, 300);
  } catch {
    return text.split(/[?#]/)[0].slice(0, 300);
  }
}

/** The violations of a body: the former format ({"csp-report": {...}}) or the Reporting API ([{type, body}]). */
function violations(payload: unknown): Violation[] {
  if (Array.isArray(payload)) {
    return payload
      .filter((item) => item && typeof item === 'object' && (item as Violation).type === 'csp-violation')
      .map((item) => ((item as { body?: Violation }).body ?? {}) as Violation);
  }
  const report = (payload as { 'csp-report'?: Violation } | null)?.['csp-report'];
  return report && typeof report === 'object' ? [report] : [];
}

export const POST: RequestHandler = async ({ request }) => {
  const length = Number(request.headers.get('content-length') ?? 0);
  if (length > MAX_BYTES) return new Response(null, { status: 413 });
  const raw = (await request.text()).slice(0, MAX_BYTES);

  let payload: unknown = null;
  try {
    payload = JSON.parse(raw);
  } catch {
    return new Response(null, { status: 400 });
  }

  const now = Date.now();
  if (now - windowStart > 60_000) {
    if (dropped > 0) logWarning('CSP violations not logged (too many in a minute)', { dropped });
    windowStart = now;
    inWindow = 0;
    dropped = 0;
  }

  for (const item of violations(payload).slice(0, 10)) {
    if (inWindow >= PER_MINUTE) {
      dropped += 1;
      continue;
    }
    inWindow += 1;
    logWarning('CSP violation', {
      disposition: String(item.disposition ?? 'enforce').slice(0, 20),
      directive: String(item['effective-directive'] ?? item.effectiveDirective ?? item['violated-directive'] ?? '').slice(0, 60),
      blocked: withoutQuery(item['blocked-uri'] ?? item.blockedURL),
      page: withoutQuery(item['document-uri'] ?? item.documentURL),
      source: withoutQuery(item['source-file'] ?? item.sourceFile),
      line: Number(item['line-number'] ?? item.lineNumber ?? 0) || null,
      sample: String(item['script-sample'] ?? item.sample ?? '').slice(0, 80) || null
    });
  }
  return new Response(null, { status: 204 });
};
