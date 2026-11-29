import { t } from '#lib/i18n/index.ts';
type AdSourceOption = {
  id: number;
  name: string;
  canImportGroups: boolean;
  canRunSnapshot: boolean;
  baseDn?: string | null;
  snapshotStatus?: string | null;
  lastSnapshotAt?: string | null;
  usersCount?: number;
  groupsCount?: number;
  objectsCount?: number;
  /** Has an active snapshot: search and browse work */
  searchable?: boolean;
  /** A snapshot is queued or running on the server */
  snapshotRunning?: boolean;
};

const asBool = (value: unknown): boolean => {
  if (typeof value === 'boolean') return value;
  const normalized = String(value ?? '').trim().toLowerCase();
  return normalized === '1' || normalized === 'true' || normalized === 'yes' || normalized === 'on';
};

const isAdLike = (row: any): boolean => {
  const type = String(row?.type ?? '').trim().toLowerCase();
  return type === 'ad' || type === 'ldap' || type === 'ldaps';
};

const hasSearchableSnapshot = (r: any): boolean => {
  const status = String(r?.last_snapshot_status ?? '').trim().toUpperCase();
  return status === 'ACTIVE' || status === 'SUCCEEDED';
};

/** Active AD sources; only those with a searchable snapshot unless includeUnsearchable (then flagged searchable=false) */
export const toAdSourceOptions = (payload: unknown, options: { includeUnsearchable?: boolean } = {}): AdSourceOption[] =>
  (Array.isArray(payload) ? payload : [])
    .filter((r: any) => {
      if (!isAdLike(r) || r?.is_active === false) return false;
      return options.includeUnsearchable === true || hasSearchableSnapshot(r);
    })
    .map((r: any) => ({
      id: Number(r?.id ?? 0),
      name: String(r?.name ?? '').trim() || t('Source #{String}', { String: String(r?.id ?? '') }),
      canImportGroups:
        r?.capabilities?.import_groups === undefined
          ? true
          : asBool(r?.capabilities?.import_groups),
      canRunSnapshot: asBool(r?.capabilities?.snapshot_enabled),
      baseDn: String(r?.base_dn ?? r?.baseDn ?? '').trim() || null,
      snapshotStatus: String(r?.last_snapshot_status ?? '').trim() || null,
      lastSnapshotAt: String(r?.last_snapshot_at ?? '').trim() || null,
      usersCount: Number(r?.last_snapshot_users_count ?? 0) || 0,
      groupsCount: Number(r?.last_snapshot_groups_count ?? 0) || 0,
      objectsCount: Number(r?.last_snapshot_objects_count ?? 0) || 0,
      searchable: hasSearchableSnapshot(r),
      snapshotRunning: asBool(r?.snapshot_running)
    }))
    .filter((r: AdSourceOption) => Number.isFinite(r.id) && r.id > 0)
    ;
