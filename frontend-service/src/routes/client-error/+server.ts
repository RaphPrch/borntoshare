import type { RequestHandler } from './$types';
import { logError, logWarning } from '#lib/logging/index.ts';
import { perMinuteLimit, readSmallJson, withoutQuery } from '#lib/server/report-intake.ts';

/**
 * The errors a page met in the browser (hooks.client.ts): a component that failed while it rendered shows the error
 * page to the person, and is logged here — the browser alone keeps it in its console. Same origin only (SvelteKit
 * refuses a cross-site text/plain POST), no session read: see report-intake.
 */
const allowed = perMinuteLimit(30, (dropped) => logWarning('Browser errors not logged (too many in a minute)', { dropped }));
const text = (value: unknown, max: number) => (value == null ? null : String(value).slice(0, max));

export const POST: RequestHandler = async ({ request }) => {
  const body = await readSmallJson(request, 8 * 1024);
  if ('status' in body) return new Response(null, { status: body.status });
  const item = (body.payload ?? {}) as Record<string, unknown>;
  if (allowed()) {
    logError('Browser error', {
      kind: 'client_error',
      status: Number(item.status) || null,
      message: text(item.message, 300),
      route: text(item.route, 120),
      path: withoutQuery(item.path),
      stack: text(item.stack, 1200)
    });
  }
  return new Response(null, { status: 204 });
};
