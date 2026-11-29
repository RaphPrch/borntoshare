/**
 * hooks.server.ts — BFF
 *
 * Responsibilities:
 * - Proxy /api/* directly to backend services
 * - Enforce authentication via cookie-session
 * - Hydrate event.locals.me
 * - Handle SvelteKit internal requests safely
 *
 * Assumptions:
 * - HTTP only
 * - Cookie-based session
 * - CSRF checked by SvelteKit against ORIGIN
 * - Direct backend service routing
 */

import { LOCALE_COOKIE, isLocale, localeFromAcceptLanguage, type Locale } from './lib/i18n';
import type { Handle, HandleServerError } from '@sveltejs/kit/hooks';
import { redirect } from '@sveltejs/kit';
import { isPublicPath, shouldSkipHydration } from './lib/server/routing/public-paths';
import { proxyApi } from './lib/server/bff/proxy';
import { hydrateUserContext } from './lib/server/auth/user-context';
import { logError } from './lib/logging';

declare const process: {
  env: Record<string, string | undefined>;
  on?: (event: 'unhandledRejection', listener: (reason: unknown) => void) => void;
};

// Node exits on an unhandled rejection: one failed background call (e.g. a fetch started
// during SSR) would take the whole frontend down for every user. Log it instead.
process.on?.('unhandledRejection', (reason) => {
  logError('Unhandled promise rejection', {
    reason: reason instanceof Error ? reason.message : String(reason)
  });
});

/* ============================================================
 * MAIN HANDLE
 * ============================================================ */

// Headers of every answer (pages, API, files): no frame, no type guessing, no referrer outside, no device API;
// HSTS once the public address is HTTPS (FRONTEND_PUBLIC_ORIGIN)
const SECURITY_HEADERS: Record<string, string> = {
  'X-Frame-Options': 'DENY',
  'X-Content-Type-Options': 'nosniff',
  'Referrer-Policy': 'strict-origin-when-cross-origin',
  'Permissions-Policy': 'camera=(), microphone=(), geolocation=(), payment=(), usb=()',
  'Cross-Origin-Opener-Policy': 'same-origin',
  ...(String(process.env.ORIGIN ?? '').startsWith('https://') ? { 'Strict-Transport-Security': 'max-age=31536000; includeSubDomains' } : {})
};

function withSecurityHeaders(response: Response): Response {
  try {
    for (const [name, value] of Object.entries(SECURITY_HEADERS)) if (!response.headers.has(name)) response.headers.set(name, value);
    return response;
  } catch {
    // Headers of a proxied answer can be read-only: copy the answer
    const copy = new Response(response.body, response);
    for (const [name, value] of Object.entries(SECURITY_HEADERS)) if (!copy.headers.has(name)) copy.headers.set(name, value);
    return copy;
  }
}

export const handle: Handle = async (input) => withSecurityHeaders(await handleRequest(input));

// Every error of a page or endpoint comes here (SvelteKit 3), the expected ones too (error(403), 404): only the
// unexpected ones (a bug, a 5xx) are logged. Nothing returned: the page keeps the default safe message, never details.
export const handleError: HandleServerError = ({ kind, error, event }) => {
  try {
    const status = kind === 'unknown' ? 500 : error.status;
    if (status < 500) return;
    logError('Server error while rendering', {
      kind,
      status,
      method: event.request.method,
      path: event.url.pathname,
      route: event.route.id,
      requestId: event.request.headers.get('x-request-id') ?? undefined,
      error: error instanceof Error ? `${error.name}: ${error.message}` : kind === 'unknown' ? String(error) : error.message,
      stack: error instanceof Error ? error.stack?.split('\n').slice(0, 6).join('\n') : undefined
    });
  } catch {
    // The hook must never throw
  }
};

const handleRequest: Handle = async ({ event, resolve }) => {
  const { url } = event;
  const locals = event.locals as { me: { id?: string | number | null } | null; locale: Locale };

  // Interface language: explicit choice (cookie) first, then the browser preference
  const cookieLocale = event.cookies.get(LOCALE_COOKIE);
  locals.locale = isLocale(cookieLocale)
    ? cookieLocale
    : localeFromAcceptLanguage(event.request.headers.get('accept-language'));
  const setHtmlLang = ({ html }: { html: string }) =>
    html.replace('<html lang="fr">', `<html lang="${locals.locale}">`);

  const tryHydrateUserContext = async () => {
    try {
      await hydrateUserContext(event);
    } catch (error: unknown) {
      logError('SSR hydration failed', {
        route: url.pathname,
        phase: 'hydrateUserContext',
        error: error instanceof Error ? error.message : String(error)
      });
      locals.me = null;
    }
  };

  /* ======================================================
   * 1️⃣ API proxy (BFF)
   * ====================================================== */
  if (url.pathname.startsWith('/api/')) {
    if (!shouldSkipHydration(url.pathname) && !url.pathname.startsWith('/api/auth/')) {
      await tryHydrateUserContext();
      // A temporary password: only the sign-in service answers (change it, sign out) until it is changed
      if ((locals.me as { must_change_password?: boolean } | null)?.must_change_password) {
        return new Response(
          JSON.stringify({ code: 'PASSWORD_CHANGE_REQUIRED', message: 'Change your temporary password first' }),
          { status: 403, headers: { 'content-type': 'application/json' } }
        );
      }
    }
    return proxyApi(event);
  }

  /* ======================================================
   * 1.5️⃣ Static/public assets: no session hydration
   * Avoids N calls to /api/auth/me during a single page load.
   * ====================================================== */
  if (shouldSkipHydration(url.pathname)) {
    locals.me = null;
    return resolve(event, {
      transformPageChunk: setHtmlLang,
      filterSerializedResponseHeaders: (name) =>
        name === 'content-type' || name === 'set-cookie'
    });
  }

  /* ======================================================
   * 2️⃣ SESSION HYDRATION (ALWAYS TRY)
   * ====================================================== */

  await tryHydrateUserContext();

  /* ======================================================
   * 3️⃣ Public routes (AFTER hydration)
   * ====================================================== */
  if (isPublicPath(url.pathname)) {
    return resolve(event, {
      transformPageChunk: setHtmlLang,
      filterSerializedResponseHeaders: (name) =>
        name === 'content-type' || name === 'set-cookie'
    });
  }

  /* ======================================================
   * 4️⃣ Private routes require auth
   * ====================================================== */
  if (!locals.me?.id) {
    const wanted = `${url.pathname}${url.search}`;
    throw redirect(
      303,
      `/login?redirect=${encodeURIComponent(wanted)}`
    );
  }

  /* ======================================================
   * 4.5️⃣ Temporary password: every page leads to its change
   * ====================================================== */
  const mustChange = (locals.me as { must_change_password?: boolean } | null)?.must_change_password === true;
  if (mustChange && url.pathname !== '/password' && !url.pathname.startsWith('/password/')) {
    throw redirect(303, '/password');
  }

  /* ======================================================
   * 5️⃣ Continue SSR
   * ====================================================== */
  return resolve(event, {
    transformPageChunk: setHtmlLang,
    filterSerializedResponseHeaders: (name) =>
      name === 'content-type' || name === 'set-cookie'
  });
};
