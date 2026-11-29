<script lang="ts">
  import { copyText } from '#lib/utils/clipboard.ts';
  import { t } from '#lib/i18n/index.ts';
  import type { AppError } from '#lib/errors/index.ts';
  import InlineAlert from './InlineAlert.svelte';

  interface Props {
    error?: AppError | null;
    collapsible?: boolean;
  }

  let { error = null, collapsible = true }: Props = $props();

  let showDetails = $state(false);

  function copyRequestId() {
    if (error?.requestId) {
      copyText(error.requestId);
    }
  }
</script>

{#if error}
  <InlineAlert tone={error.level === 'warning' ? 'warning' : 'error'} class="error-notice">
    <div>{error.message}</div>

    {#if error.hint && (!collapsible || showDetails)}
      <div class="error-hint">{error.hint}</div>
    {/if}

    {#if error.requestId}
      <div class="error-meta">
        <span>{t('Request ID :')}</span>
        <code>{error.requestId}</code>
        <button class="link-btn" type="button" onclick={copyRequestId} title={t('Copy the request ID')}>
          {t('Copy')}
        </button>
      </div>
    {/if}

    {#snippet actions()}
      
        {#if collapsible && error.hint}
          <button class="link-btn" type="button" onclick={() => (showDetails = !showDetails)}>
            {showDetails ? t('Hide details') : t('View details')}
          </button>
        {/if}
      
      {/snippet}
  </InlineAlert>
{/if}

<style>
  :global(.error-notice) {
    margin: 12px 0;
  }

  .error-hint {
    margin-top: 4px;
    opacity: 0.9;
  }

  .error-meta {
    display: flex;
    align-items: center;
    gap: 6px;
    margin-top: 8px;
    font-size: var(--b2s-fs-xs);
  }

  .error-meta code {
    background: rgba(0, 0, 0, 0.05);
    padding: 2px 4px;
    border-radius: var(--b2s-radius-sm);
  }

  .link-btn {
    background: none;
    border: none;
    padding: 0;
    cursor: pointer;
    font-size: var(--b2s-fs-xs);
    text-decoration: underline;
    color: inherit;
  }
</style>
