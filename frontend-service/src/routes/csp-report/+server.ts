import type { RequestHandler } from './$types';
import { logWarning } from '#lib/logging/index.ts';
import { perMinuteLimit, readSmallJson, withoutQuery } from '#lib/server/report-intake.ts';

/**
 * Where the browsers report what the Content-Security-Policy blocked (or would block: the report-only policy of
 * vite.config.js). Public and without session (the sign-in page reports too): see report-intake.
 */
const allowed = perMinuteLimit(60, (dropped) => logWarning('CSP violations not logged (too many in a minute)', { dropped }));

type Violation = Record<string, unknown>;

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
  const body = await readSmallJson(request, 16 * 1024);
  if ('status' in body) return new Response(null, { status: body.status });
  for (const item of violations(body.payload).slice(0, 10)) {
    if (!allowed()) continue;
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
