import type { PageServerLoad } from './$types';
import type { StorageEndpointContext, StorageEndpointOverview } from '#lib/api/storage-endpoints.ts';
import { apiServerGetList } from '#lib/server/api-server.ts';
import { redirect, error } from '@sveltejs/kit';
import { requireAuth } from '#lib/server/require-auth.ts';

export const load: PageServerLoad = async (event) => {
  await requireAuth(event);

  const parentData = await event.parent();
  const parentTags = Array.isArray(parentData?.tags) ? parentData.tags : null;

  const id = Number(event.params.id);
  if (Number.isNaN(id)) {
    throw error(400, 'Invalid storage endpoint id');
  }

  const [endpointRows, roots, tags, activity, storageRootAlerts, identitySources, catalog] = await Promise.all([
    apiServerGetList<StorageEndpointContext>('/storage-endpoints/context', event),
    // The folders and alerts of this server only: the whole lists weighed megabytes with thousands of folders
    apiServerGetList(`/storage-roots/context?storage_endpoint_id=${id}`, event),
    parentTags ? Promise.resolve(parentTags) : apiServerGetList('/tags', event),
    apiServerGetList(`/activity/by-target?target_type=storage_endpoint&target_id=${id}&limit=120`, event),
    apiServerGetList(`/governance-alerts?scope_type=storage_root&status=open&storage_endpoint_id=${id}&limit=2000`, event).catch(() => []),
    // Names only, for the Connection card
    apiServerGetList<{ id: number; name: string }>('/identity-sources', event).catch(() => []),
    // Shares found by the last search, managed or not
    apiServerGetList<Record<string, any>>('/storage-roots/discovered/servers', event).catch(() => [])
  ]);

  const endpoints: StorageEndpointOverview[] = endpointRows.map((row) => ({
    id: row.storage_endpoint_id,
    name: row.storage_endpoint_name,
    type: row.storage_endpoint_type,
    protocol: row.protocol ?? row.storage_endpoint_type ?? null,
    host: row.host ?? null,
    port: row.port ?? null,
    bind_dn: row.bind_dn ?? null,
    bind_password_ref: row.bind_password_ref ?? null,
    auth_username: row.auth_username ?? null,
    auth_secret_ref: row.auth_secret_ref ?? null,
    status: row.status ?? null,
    last_probe_status: row.last_probe_status ?? null,
    last_probe_at: row.last_probe_at ?? null,
    last_probe_message: row.last_probe_message ?? null,
    operational_state: row.operational_state ?? null,
    // A DFS namespace has no connection test: its last reading (dfs_snapshot) gives its state in the list
    capabilities: (row as any).capabilities ?? null,
    pending_requests_count: row.pending_requests_count ?? null,
    is_active: Boolean(row.is_active),
    zone_id: row.zone_id ?? null,
    zone_name: row.zone_name ?? null,
    identity_source_id: (row as any).identity_source_id ?? null,
    description: (row as any).description ?? null,
    roots_count: row.roots_count ?? null
  }));

  const enriched = endpoints ?? [];

  // If URL id is stale (deleted), redirect to the first endpoint.
  if (enriched.length > 0 && !enriched.some((e: any) => Number(e.id) === id)) {
    throw redirect(302, `/admin/storage-endpoints/${enriched[0].id}`);
  }

  return {
    endpoints: enriched,
    tags,
    roots,
    storageRootAlerts: Array.isArray(storageRootAlerts) ? storageRootAlerts : [],
    activity,
    identitySourceNames: Object.fromEntries(
      (Array.isArray(identitySources) ? identitySources : []).map((source) => [String(source.id), String(source.name ?? '')])
    ) as Record<string, string>,
    pendingRequests: [],
    catalog: Object.fromEntries(catalog.map((row) => [String(row.storage_endpoint_id), row]))
  };
};
