/**
 * Main navigation of the v2 interface: four sections, each item with the paths it covers. Only the entries whose
 * page works are listed (no empty screen): Change Monitoring and Storage Passport wait for their feature.
 * The ☰ menu of the top bar draws it, the context bar takes its breadcrumb and tabs from it (section › page).
 * The menu names are product names (kept in English in both languages, as chosen for v2).
 */
import { t } from '#lib/i18n/index.ts';

/** `menu: false`: a tab of the context bar that the ☰ menu does not repeat (the entry itself already leads there) */
export type NavTab = { href: string; label: string; also?: string[]; menu?: boolean };
export type NavItem = {
  href: string;
  /** Pages gathered under this entry: underlined tabs under the top bar */
  tabs?: NavTab[];
  label: string;
  icon: string;
  /** Paths (prefixes) that belong to this item, besides its href */
  also?: string[];
  count?: number;
  danger?: boolean;
  /** The main action of the entry: shown at the right of the context bar, at the same place on each of its pages */
  action?: { href: string; label: string; icon: string };
};
export type NavSection = { key: string; label: string; items: NavItem[] };

export type NavContext = {
  admin: boolean;
  /** Administrators and guardians */
  staff: boolean;
  features: string[];
  pending: number;
  critical: number;
};

export function buildNav(ctx: NavContext): NavSection[] {
  const governance = ctx.features.includes('governance');
  const fives = ctx.features.includes('fives');
  const sections: NavSection[] = [
    { key: 'workspace', label: t('Workspace'), items: [
      { href: '/dashboard', label: t('Dashboard'), icon: 'bi-grid-1x2', also: ['/live'] },
      // Questions on the folders, answered as lists to export (administrators and guardians); /pilot redirects here
      ...(ctx.staff ? [{ href: '/assistant', label: t('Assistant'), icon: 'bi-chat-square-text', also: ['/pilot'] }] : []),
      // What waits for this person: requests to decide, reviews, alerts, recommendations, their own requests
      { href: '/tasks', label: t('My Tasks'), icon: 'bi-check2-square' }
    ] },
    {
      key: 'governance',
      label: t('Governance'),
      items: [
        // Adding folders: the « + » of the folder list (no button in the top bar)
        { href: '/storage-roots', label: t('Storage Roots'), icon: 'bi-folder2-open' },
        // Requests and (administrators, guardians) the access reviews
        ...(governance ? [{ href: '/access-requests', label: t('Access Management'), icon: 'bi-shield-check', also: ['/access-reviews'], count: ctx.pending,
            tabs: [{ href: '/access-requests', label: t('Requests'), menu: false },
              ...(ctx.staff ? [{ href: '/access-reviews', label: t('Reviews') }] : [])] }] : []),
        // One page: everything for an administrator (health, alerts, events, jobs), what concerns them for a guardian
        ...(ctx.admin
          ? [{ href: '/observability', label: t('Governance Jobs'), icon: 'bi-list-task', count: ctx.critical, danger: true }]
          : ctx.staff ? [{ href: '/observability/mine', label: t('Governance Jobs'), icon: 'bi-list-task' }] : []),
        // Automations of the governance (tags, alerts, scans… on a rule): administrators
        ...(ctx.admin ? [{ href: '/policies', label: t('Policies'), icon: 'bi-magic' }] : [])
      ]
    },
    {
      key: 'intelligence',
      label: t('Storage Intelligence'),
      // The 5S module (licensed and switched on) brings Explorer, Inventory and Analytics; the recommendations and
      // the cockpit of the data comes from the governance and stays without it
      items: ctx.staff
        ? [
            ...(fives
              ? [
                  // Every page of one folder (content, 5S workshop, duplicates, rights to review, report) belongs to Explorer
                  { href: '/five-s/explore', label: t('Explorer'), icon: 'bi-columns-gap', also: ['/five-s/duplicates', '/five-s/access', '/five-s/report'] },
                  { href: '/five-s/scanner', label: t('Inventory'), icon: 'bi-list-ul' },
                  { href: '/five-s', label: t('Analytics'), icon: 'bi-bar-chart' }
                ]
              : []),
            // The cockpit of the data: the state now, what to handle, the storage map, the exposure, the reports
            { href: '/insights', label: t('Insights & Recommendations'), icon: 'bi-lightbulb', also: ['/reports'],
              tabs: [{ href: '/insights', label: t('Overview'), menu: false },
                { href: '/insights/recommendations', label: t('Recommendations') },
                ...(ctx.admin ? [{ href: '/insights/topology', label: t('Topology') }] : []),
                ...(governance ? [{ href: '/insights/exposure', label: t('Exposure') }] : []),
                { href: '/reports', label: t('Reports') }] }
          ]
        : []
    },
    {
      key: 'administration',
      label: t('Administration'),
      items: ctx.admin
        ? [
            // Their configuration; their state is the Topology tab of Insights & Recommendations
            { href: '/admin/storage-endpoints', label: t('Storage Endpoints'), icon: 'bi-hdd-stack',
              action: { href: '/admin/storage-endpoints/new', label: t('Add a server'), icon: 'bi-plus-lg' } },
            // Zones: an entry of their own (no longer a tab of the servers)
            { href: '/admin/zones', label: t('Zones'), icon: 'bi-geo-alt',
              action: { href: '/admin/zones/new', label: t('Add a zone'), icon: 'bi-plus-lg' } },
            { href: '/admin/identity', label: t('Identity & Users'), icon: 'bi-people', also: ['/admin/identity-sources'],
              tabs: [{ href: '/admin/identity', label: t('Identities'), menu: false }, { href: '/admin/identity-sources', label: t('Directories') }] },
            { href: '/admin/advanced-settings', label: t('Settings'), icon: 'bi-sliders', also: ['/admin/tags'],
              tabs: [{ href: '/admin/advanced-settings', label: t('Settings'), menu: false }, { href: '/admin/tags', label: t('Tags') }] }
          ]
        : []
    }
  ];
  return sections.filter((section) => section.items.length > 0);
}

const covers = (prefix: string, path: string) => path === prefix || path.startsWith(`${prefix}/`);

/** The item of the current page: the longest matching prefix wins (Explorer before Analytics). */
export function activeItem(sections: NavSection[], path: string): { section: NavSection; item: NavItem } | null {
  let best: { section: NavSection; item: NavItem; length: number } | null = null;
  for (const section of sections) {
    for (const item of section.items) {
      for (const prefix of [item.href, ...(item.also ?? [])]) {
        if (covers(prefix, path) && (!best || prefix.length > best.length)) best = { section, item, length: prefix.length };
      }
    }
  }
  return best ? { section: best.section, item: best.item } : null;
}
