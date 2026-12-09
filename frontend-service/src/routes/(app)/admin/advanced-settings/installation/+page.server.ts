import { requireAuth } from '#lib/server/require-auth.ts';
import { apiServerGetData } from '#lib/server/api-server.ts';
import type { InstallationInfo } from '#lib/api/infrastructure.ts';

export const load = async (event) => {
  await requireAuth(event);
  const installation = await apiServerGetData<InstallationInfo>('/infrastructure/installation', event).catch(() => null);
  return { installation };
};
