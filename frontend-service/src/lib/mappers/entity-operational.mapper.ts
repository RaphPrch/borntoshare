import { t } from '#lib/i18n/index.ts';
type OperationalHeaderTone = 'success' | 'warning' | 'danger' | 'neutral' | 'info';

type StorageEndpointOperationalAttentionInput = {
  healthLabel: string;
  healthDetail?: string | null;
  hostReady: boolean;
  hostLabel?: string | null;
  pendingRequestCount: number;
  provisioningWarnings?: string[];
};

export const healthLabelToOperationalTone = (healthLabel: 'ok' | 'warning'): OperationalHeaderTone =>
  healthLabel === 'ok' ? 'success' : 'warning';

export const endpointHealthToOperationalTone = (health: string): OperationalHeaderTone => {
  const normalized = String(health ?? '').trim().toLowerCase();
  if (normalized === 'healthy' || normalized === 'reachable' || normalized === 'success') return 'success';
  if (normalized === 'degraded' || normalized === 'checking' || normalized === 'running') return 'warning';
  return 'danger';
};

export const visualToneToOperationalTone = (tone: string): OperationalHeaderTone => {
  const normalized = String(tone ?? '').trim().toLowerCase();
  if (normalized === 'success' || normalized === 'healthy' || normalized === 'reachable' || normalized === 'ok') {
    return 'success';
  }
  if (
    normalized === 'danger' ||
    normalized === 'error' ||
    normalized === 'failed' ||
    normalized === 'unhealthy' ||
    normalized === 'unreachable'
  ) {
    return 'danger';
  }
  if (normalized === 'info') return 'info';
  if (normalized === 'neutral') return 'neutral';
  return 'warning';
};

export function buildStorageEndpointOperationalAttentionItems(
  input: StorageEndpointOperationalAttentionInput
): string[] {
  const healthLabel = String(input.healthLabel ?? '').trim();
  const healthDetail = String(input.healthDetail ?? '').trim();
  const hostLabel = String(input.hostLabel ?? '').trim();
  const pendingRequestCount = Math.max(0, Number(input.pendingRequestCount ?? 0));
  const provisioningWarnings = (input.provisioningWarnings ?? [])
    .map((message) => String(message ?? '').trim())
    .filter(Boolean);

  const items = [
    // healthLabel is already translated: compare with the translated labels
    healthLabel === t('Reachable')
      ? null
      : healthLabel === t('Unreachable')
        ? t('Endpoint is currently unreachable.')
      : `${healthLabel || t('Endpoint status unknown')}${healthDetail ? `: ${healthDetail}` : '.'}`,
    input.hostReady ? null : hostLabel ? t('Endpoint host is missing: {hostLabel}', { hostLabel }) : t('Endpoint host is missing.'),
    pendingRequestCount > 0
      ? t('{pendingRequestCount} access request{value} waiting for review.', { pendingRequestCount, value: (pendingRequestCount > 1 ? 's are' : ' is') })
      : null,
    ...provisioningWarnings
  ].filter(Boolean) as string[];

  return [...new Set(items)];
}
