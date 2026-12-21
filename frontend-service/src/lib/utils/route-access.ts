// Who may open which page of the app (the layout redirects, the menu hides the same entries): one place for the rules.
// The data stays protected by core-service whatever this says; this only spares a page that would answer « forbidden ».

export type AccessContext = { admin: boolean; staff: boolean; features: string[] };

const covers = (prefix: string, path: string) => path === prefix || path.startsWith(`${prefix}/`);

/** The screens about the folders: administrators and guardians (a user has his requests and his folders) */
export const STAFF_ONLY = ['/observability', '/insights', '/reports', '/five-s', '/exposure', '/assistant', '/pilot', '/access-reviews'];
/** The map of the servers (their hosts, the messages of their probes) */
export const ADMIN_ONLY = ['/insights/topology'];

/** Advanced settings of the access governance only: gone on an installation for the 5S only */
export const GOVERNANCE_SETTINGS = ['/admin/advanced-settings/naming-policies', '/admin/advanced-settings/governance'];

/** Where to send someone who may not open `path`; null when the page is his */
export function redirectFor(path: string, ctx: AccessContext): string | null {
  if (!ctx.staff && STAFF_ONLY.some((prefix) => covers(prefix, path))) return '/dashboard';
  if (!ctx.admin && ADMIN_ONLY.some((prefix) => covers(prefix, path))) return '/dashboard';
  // An installation for the 5S only: no access request, no exposure; the dashboard of a guardian is the 5S
  if (!ctx.features.includes('governance')) {
    // Its settings too: the names of the access groups, the rules of the requests
    // To the first section left (the bare /admin/advanced-settings leads to the naming policy: it would loop)
    if (GOVERNANCE_SETTINGS.some((prefix) => covers(prefix, path))) return '/admin/advanced-settings/user-sessions';
    const home = ctx.features.includes('fives') && ctx.staff ? '/five-s' : '/dashboard';
    if (covers('/access-requests', path) || covers('/exposure', path) || covers('/insights/exposure', path) || (path === '/dashboard' && ctx.staff && !ctx.admin)) {
      return path === home ? null : home;
    }
  }
  return null;
}
