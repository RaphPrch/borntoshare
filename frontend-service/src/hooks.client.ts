import type { HandleClientError } from '@sveltejs/kit/hooks';

/**
 * An error in the browser (a component that fails while it renders, a load that throws): SvelteKit shows the error
 * page of the route; the error is sent to the BFF (/client-error) to be logged, the browser alone would keep it in
 * its console. Pages not found are not errors of the app. Never throws: the error page must show whatever happens.
 */
export const handleError: HandleClientError = ({ kind, error, event }) => {
  try {
    // SvelteKit 3: app errors (error(…)) and its own (404…) carry their status; anything else is a bug (500)
    const status = kind === 'unknown' ? 500 : error.status;
    if (status === 404) return;
    const failure = error instanceof Error ? error : null;
    void fetch('/client-error', {
      method: 'POST',
      keepalive: true,
      headers: { 'content-type': 'text/plain' },
      body: JSON.stringify({
        status,
        message: failure?.message ?? (kind === 'unknown' ? String(error) : error.message),
        route: event.route?.id ?? null,
        path: event.url.pathname,
        stack: failure?.stack?.split('\n').slice(0, 8).join('\n') ?? null
      })
    }).catch(() => undefined);
  } catch {
    // nothing to do: the error page shows anyway
  }
};
