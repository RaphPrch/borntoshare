<script lang="ts">
  import LoadingState from '#lib/components/ui/LoadingState.svelte';
  import { t } from '#lib/i18n/index.ts';
  import AppModal from '#lib/components/ui/AppModal.svelte';

  type EndpointChoiceItem = {
    id: number;
    name: string;
    host?: string | null;
    zoneName?: string | null;
  };


  interface Props {
    open?: boolean;
    existingEndpoints?: EndpointChoiceItem[];
    loading?: boolean;
    busyAttachId?: number | null;
    onClose?: () => void;
    onCreateNew?: () => void;
    onAttachExisting?: (endpointId: number) => void;
  }

  let {
    open = false,
    existingEndpoints = [],
    loading = false,
    busyAttachId = null,
    onClose = () => {},
    onCreateNew = () => {},
    onAttachExisting = () => {}
  }: Props = $props();
</script>

<AppModal
  {open}
  {onClose}
  size="md"
  title={t('Add endpoint')}
  subtitle={t('Choose whether to create a new endpoint or attach an existing one to this zone.')}
  iconClass="bi bi-hdd-network"
>
  <section class="z-ep-choice">

    <div class="z-ep-choice__actions">
      <button type="button" class="b2s-btn b2s-btn-primary" onclick={onCreateNew}>
        <i class="bi bi-plus-lg"></i>
        {t('Create new endpoint')}
      </button>
    </div>

    <div class="z-ep-choice__existing">
      <h3>{t('Attach existing endpoint')}</h3>

      {#if loading}
        <LoadingState skeleton="rows" rows={3}>{t('Loading endpoints…')}</LoadingState>
      {:else if existingEndpoints.length === 0}
        <div class="b2s-text-muted-note">{t('No existing endpoint available.')}</div>
      {:else}
        <ul class="z-ep-choice__list">
          {#each existingEndpoints as ep (ep.id)}
            <li>
              <div class="z-ep-choice__meta">
                <strong>{ep.name}</strong>
                <span>{ep.host ?? '—'}</span>
                <span>{ep.zoneName ? t('Current zone: {zoneName}', { zoneName: ep.zoneName }) : t('No zone')}</span>
              </div>
              <button
                type="button"
                class="b2s-btn b2s-btn-secondary b2s-btn-sm"
                onclick={() => onAttachExisting(ep.id)}
                disabled={busyAttachId === ep.id}
              >
                {busyAttachId === ep.id ? t('Attaching…') : t('Attach')}
              </button>
            </li>
          {/each}
        </ul>
      {/if}
    </div>
  </section>
</AppModal>

<style>
  .z-ep-choice {
    display: grid;
    gap: 14px;
  }

  .z-ep-choice__existing h3 {
    margin: 0 0 8px;
    font-size: var(--b2s-fs-lg);
  }

  .z-ep-choice__list {
    list-style: none;
    margin: 0;
    padding: 0;
    display: grid;
    gap: 8px;
    max-height: 280px;
    overflow: auto;
  }

  .z-ep-choice__list li {
    border: 1px solid var(--b2s-color-border-soft);
    border-radius: var(--b2s-radius-md);
    padding: 10px 12px;
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 10px;
  }

  .z-ep-choice__meta {
    display: grid;
    gap: 2px;
    min-width: 0;
  }

  .z-ep-choice__meta span {
    color: var(--b2s-color-text-muted);
    font-size: var(--b2s-fs-sm);
  }

  .b2s-text-muted-note {
    color: var(--b2s-color-text-muted);
  }
</style>
