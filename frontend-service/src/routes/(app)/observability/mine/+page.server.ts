import { redirect } from '@sveltejs/kit';
import type { PageServerLoad } from './$types';
import { apiServerGetList } from '#lib/server/api-server.ts';
import { requireAuth } from '#lib/server/require-auth.ts';

/** Monitoring of a user who is not an administrator: their actions, their requests, the folders they guard. */
export const load: PageServerLoad = async (event) => {
  const me = await requireAuth(event);
  // An administrator has one view of everything (its events tab holds theirs too)
  if (me.is_admin === true) throw redirect(302, '/observability?tab=events');
  const events = await apiServerGetList<Record<string, any>>('/activity/mine?limit=150', event).catch(() => null);
  return { events: events ?? [], failed: events === null };
};
