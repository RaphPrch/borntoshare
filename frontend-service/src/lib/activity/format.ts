import type { ActivityEvent } from '#lib/api/activity.ts';
import { renderActivity } from './formatter';
import { badgeClass } from './severity';

/**
 * Shared activity formatter used across the app.
 */
type ActivityCardItem = {
  title: string;
  subtitle1?: string | null;
  subtitle2?: string | null;
  timeLabel?: string | null;
  variant?: 'ok' | 'warn' | 'soft';
  icon?: string;
  // mapped extras consumed by UI cards
  badgeLabel?: string;
  badgeKind?: 'info' | 'admin' | 'critical';
  badgeClass?: string;
};

/**
 * An event that only says a task was started (« …_requested », « …_queued », « …_started »): its « success » means the
 * task was handed to the worker, not that it was done. Its end has its own event (done or failed).
 */
export function isLaunchEvent(ev: { action?: unknown; outcome?: unknown; result?: unknown }): boolean {
  const outcome = String(ev?.outcome ?? ev?.result ?? '').toLowerCase();
  return /[._](requested|queued|started)$/.test(String(ev?.action ?? '')) && !['failure', 'failed', 'error', 'denied'].includes(outcome);
}

export function formatActivityItem(ev: ActivityEvent): ActivityCardItem {
  const r = renderActivity(ev as any);

  const outcome = String((ev as any)?.outcome ?? (ev as any)?.result ?? '').toLowerCase();
  const variant: ActivityCardItem['variant'] =
    r.badge.kind === 'critical' ? 'warn' :
    r.badge.kind === 'admin' ? 'warn' :
    outcome === 'success' && !isLaunchEvent(ev as any) ? 'ok' : 'soft';

  return {
    title: r.title,
    subtitle1: r.description,
    variant,
    icon: r.icon,
    badgeLabel: r.badge.label,
    badgeKind: r.badge.kind,
    badgeClass: badgeClass(r.badge.kind)
  };
}
