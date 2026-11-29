<script lang="ts">
  import { t } from '#lib/i18n/index.ts';
  import { formatDateTime } from '#lib/utils/format.ts';
  import { statusLabel } from '#lib/utils/infrastructure.ts';
  import type { HistoryPoint } from '#lib/api/infrastructure.ts';

  
  interface Props {
    /** Last checks of a component, oldest first (one segment each, empty slots on the left) */
    points?: HistoryPoint[];
    slots?: number;
  }

  let { points = [], slots = 32 }: Props = $props();

  let recent = $derived(points.slice(-slots));
  let padding = $derived(Math.max(0, slots - recent.length));
</script>

<div class="avail" role="img" aria-label={t('Availability over the last checks')}>
  {#each Array(padding) as _, i (i)}
    <span class="avail__seg is-empty" title={t('No check')}></span>
  {/each}
  {#each recent as point, i (i)}
    <span
      class={`avail__seg is-${point.status}`}
      title={`${formatDateTime(point.at)} · ${statusLabel(point.status)}${point.latency_ms !== null ? ` · ${point.latency_ms} ms` : ''}`}
    ></span>
  {/each}
</div>

<style>
  .avail {
    display: grid;
    grid-auto-flow: column;
    grid-auto-columns: 1fr;
    gap: 2px;
    height: 22px;
    min-width: 120px;
  }

  .avail__seg {
    border-radius: 2px;
    background: var(--b2s-color-border-soft);
  }

  .avail__seg.is-healthy {
    background: var(--b2s-color-success);
  }

  .avail__seg.is-degraded {
    background: var(--b2s-color-warning);
  }

  .avail__seg.is-down {
    background: var(--b2s-color-danger);
  }

  .avail__seg.is-unknown {
    background: var(--b2s-color-border-mid);
  }

  .avail__seg.is-empty {
    background: var(--b2s-color-neutral-soft);
  }
</style>
