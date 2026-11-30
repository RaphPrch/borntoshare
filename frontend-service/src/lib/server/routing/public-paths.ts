const PUBLIC_PATH_PREFIXES = [
  '/login',
  '/logout',
  '/sso/',
  '/_app',
  '/favicon',
  '/css',
  '/api/auth',
  // Supervision check (Centreon…), protected by its own read-only token
  '/monitoring/',
  // What the browser reports on its own: Content-Security-Policy violations (also from the sign-in page), page errors
  '/csp-report',
  '/client-error'
];

// No session read for these (the reports of the browser: a burst would ask the sign-in service each time)
const STATIC_PATH_PREFIXES = ['/favicon', '/_app', '/css', '/csp-report', '/client-error'];

export function isPublicPath(pathname: string): boolean {
  return PUBLIC_PATH_PREFIXES.some((p) => pathname.startsWith(p));
}

export function shouldSkipHydration(pathname: string): boolean {
  return STATIC_PATH_PREFIXES.some((p) => pathname.startsWith(p));
}

