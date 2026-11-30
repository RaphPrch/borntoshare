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
  // What the Content-Security-Policy blocked, reported by the browser (also from the sign-in page)
  '/csp-report'
];

// No session read for these (/csp-report: a burst of reports would ask the sign-in service each time)
const STATIC_PATH_PREFIXES = ['/favicon', '/_app', '/css', '/csp-report'];

export function isPublicPath(pathname: string): boolean {
  return PUBLIC_PATH_PREFIXES.some((p) => pathname.startsWith(p));
}

export function shouldSkipHydration(pathname: string): boolean {
  return STATIC_PATH_PREFIXES.some((p) => pathname.startsWith(p));
}

