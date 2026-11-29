<script module lang="ts">
  export type ZonesSidebarZone = {
    id: number;
    name: string;
    code?: string | null;
    is_active?: boolean;
    healthLabel?: "ok" | "warning";
    endpointCount?: number;
    storage_roots_count?: number | null;
    reviewRoots?: number;
  };
</script>

<script lang="ts">
  import { t } from '#lib/i18n/index.ts';
  import EntitySidebarTree, {
    type EntityTreeNode
  } from "#lib/components/entity/EntitySidebarTree.svelte";

  
  
  interface Props {
    zones?: ZonesSidebarZone[];
    /** « + » next to the search (see EntitySidebarTree) */
    onAdd?: (() => void) | null;
    addLabel?: string;
    selectedZoneId?: number | null;
    onSelectZone?: ((id: number) => void) | null;
    /** Right click on a zone: its menu */
    onZoneMenu?: ((zone: ZonesSidebarZone, event: MouseEvent) => void) | null;
  }

  let {
    zones = [],
    onAdd = null,
    addLabel = '',
    selectedZoneId = null,
    onSelectZone = null,
    onZoneMenu = null
  }: Props = $props();

  let q = $state("");
  let filter = $state("all");

  let sortedZones = $derived([...zones].sort((a, b) => {
    const byName = String(a?.name ?? "").localeCompare(String(b?.name ?? ""), "fr", {
      sensitivity: "base",
    });
    if (byName !== 0) return byName;
    return Number(a?.id ?? 0) - Number(b?.id ?? 0);
  }));

  let filtered = $derived(sortedZones.filter((z) => filter === "all" || z.healthLabel === "warning"));
  let warningCount = $derived(zones.filter((z) => z.healthLabel === "warning").length);
  let filters = $derived([
    { key: "all", label: t("All"), count: zones.length },
    { key: "warning", label: t("Needs attention"), count: warningCount }
  ]);
  const endpointsLabel = (count: number) =>
    count === 1 ? t("1 endpoint") : t("{count} endpoints", { count });

  let nodes = $derived(filtered.map((zone): EntityTreeNode => ({
    key: `zone:${zone.id}`,
    label: zone.name,
    subtitle: [
      zone.code,
      endpointsLabel(Number(zone.endpointCount ?? 0)),
      Number(zone.storage_roots_count ?? 0) ? t('{count} folders', { count: Number(zone.storage_roots_count) }) : null
    ].filter(Boolean).join(" · "),
    icon: "bi-geo-alt",
    iconTone: "zone",
    selectId: zone.id,
    dot: zone.healthLabel === "warning" ? "warning" : null,
    badges: Number(zone.reviewRoots ?? 0) > 0
      ? [{ label: String(zone.reviewRoots), tone: "warning" as const, title: t('{count} folder(s) to review', { count: Number(zone.reviewRoots) }) }]
      : [],
    health: Number(zone.storage_roots_count ?? 0) > 0
      ? {
          ok: Math.max(0, Number(zone.storage_roots_count ?? 0) - Number(zone.reviewRoots ?? 0)),
          review: Math.min(Number(zone.reviewRoots ?? 0), Number(zone.storage_roots_count ?? 0))
        }
      : null,
    searchText: zone.code ?? null
  })));
</script>

<EntitySidebarTree
  {onAdd}
  addLabel={addLabel || undefined}
  ariaLabel={t('Zones')}
  searchPlaceholder={t('Search zone or code')}
  searchAriaLabel={t('Search zone or code')}
  emptyLabel={t('No zone matches your search.')}
  query={q}
  {nodes}
  selectedId={selectedZoneId}
  {filters}
  activeFilter={filter}
  onFilter={(key) => (filter = key)}
  onQueryChange={(value) => (q = value)}
  onSelect={(id) => onSelectZone?.(Number(id))}
  onContextMenu={onZoneMenu ? (node, event) => {
    const zone = zones.find((entry) => Number(entry.id) === Number(node.selectId));
    if (zone) onZoneMenu?.(zone, event);
  } : null}
/>
