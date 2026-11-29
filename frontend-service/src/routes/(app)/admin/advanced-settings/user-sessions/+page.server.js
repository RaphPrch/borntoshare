import { requireAuth } from '#lib/server/require-auth.ts';
import { apiServerGet } from '#lib/server/api-server.ts';

export const load = async (event) => {
  await requireAuth(event);

  const sessionsPayload = await apiServerGet('/auth/admin/sessions', event);

  return {
    sessions: Array.isArray(sessionsPayload?.sessions) ? sessionsPayload.sessions : []
  };
};
