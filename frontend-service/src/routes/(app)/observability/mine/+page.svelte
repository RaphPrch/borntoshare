<script lang="ts">
  import SegmentedFilter from '#lib/components/ui/SegmentedFilter.svelte';
  import StatusBadge from '#lib/components/ui/StatusBadge.svelte';
  import { t } from '#lib/i18n/index.ts';
  import EmptyStateInline from '#lib/components/ui/EmptyStateInline.svelte';
  import InlineAlert from '#lib/components/ui/InlineAlert.svelte';
  import { formatActivityItem, isLaunchEvent } from '#lib/activity/format.ts';
  import { formatDateTime } from '#lib/utils/format.ts';
  import type { StatusVariant } from '#lib/utils/status.ts';

  interface Props {
    data: { events: Record<string, any>[]; failed: boolean };
  }

  let { data }: Props = $props();

  let filter = $state<'all' | 'failed'>('all');
  const isFailure = (event: Record<string, any>) => /fail|error|denied|refus/i.test(String(event.outcome ?? event.result ?? ''));
  // As in the events of the administrators: a task only handed to the worker is « launched », not « succeeded »
  const badge = (event: Record<string, any>): { label: string; variant: StatusVariant } =>
    isFailure(event) ? { label: t('Failure'), variant: 'error' }
      : isLaunchEvent(event) ? { label: t('Launched'), variant: 'info' }
        : { label: t('Success'), variant: 'success' };
  let shown = $derived(data.events.filter((event) => filter === 'all' || isFailure(event)));
  let failures = $derived(data.events.filter(isFailure).length);
</script>

<svelte:head><title>{t('Monitoring')} · BornToShare</title></svelte:head>

<section class="b2s-page mine">
  <h1 class="visually-hidden">{t('Monitoring')}</h1>
  <div class="mine__bar">
    <SegmentedFilter ariaLabel={t('Filter the events')} bind:value={filter} options={[
      { key: 'all', label: t('All'), count: data.events.length },
      { key: 'failed', label: t('Failures'), count: failures }
    ]} />
  </div>

  {#if data.failed}<InlineAlert tone="warning">{t('The activity log cannot be read for now.')}</InlineAlert>{/if}

  <section class="b2s-card mine__card">
    {#if shown.length === 0}
      <EmptyStateInline message={filter === 'failed' ? t('No failure.') : t('Nothing yet: your requests and their decisions appear here.')} />
    {:else}
      <div class="b2s-table-wrap">
        <table class="b2s-table">
          <thead>
            <tr>
              <th class="col-date">{t('Date')}</th>
              <th class="col-result">{t('Result')}</th>
              <th>{t('Event')}</th>
              <th class="col-actor">{t('Actor')}</th>
            </tr>
          </thead>
          <tbody>
            {#each shown as event (event.id)}
              {@const item = formatActivityItem(event as any)}
              {@const status = badge(event)}
              <tr>
                <td class="col-date">{formatDateTime(event.created_at ?? event.event_time)}</td>
                <td><StatusBadge compact variant={status.variant} label={status.label} /></td>
                <td class="mine__main"><strong>{item.title ?? t('Event')}</strong>{#if item.subtitle1}<small>{item.subtitle1}</small>{/if}</td>
                <td class="col-actor">{event.actor_display_name ?? event.actor_display ?? ''}</td>
              </tr>
            {/each}
          </tbody>
        </table>
      </div>
    {/if}
  </section>
</section>

<style>
  .mine { display: flex; flex-direction: column; gap: 16px; padding: var(--b2s-page-padding); }
  .mine__bar { display: flex; justify-content: flex-end; }
  .mine__card { overflow: hidden; }
  .col-date { width: 170px; white-space: nowrap; }
  .col-result { width: 120px; }
  .col-actor { width: 200px; }
  .mine__main { display: flex; flex-direction: column; min-width: 0; }
  .mine__main strong { font-weight: 500; }
  .mine__main small { color: var(--b2s-color-text-muted); font-size: var(--b2s-font-micro); }
</style>
