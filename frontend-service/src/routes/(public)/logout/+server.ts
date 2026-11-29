import type { RequestHandler } from './$types';
import { toAppError } from '#lib/errors/index.ts';
import { logAppError } from '#lib/logging/index.ts';

export const POST: RequestHandler = async ({ fetch }) => {
  let res: Response;

  try {
    // Passe par hooks.server.ts → auth-service
    res = await fetch('/api/auth/logout', {
      method: 'POST'
    });
  } catch (err) {
    const appError = toAppError(err, { source: 'ssr' });
    logAppError(appError, {
      action: 'auth.logout.upstream_unreachable',
      route: '/logout'
    });
    return Response.json(
      { message: 'Authentication service unreachable' },
      { status: 503 }
    );
  }

  if (!res.ok) {
    return Response.json(
      { message: 'Logout failed' },
      { status: res.status }
    );
  }

  // Auth-service renvoie Set-Cookie (session expirée)
  return Response.json({ ok: true });
};
