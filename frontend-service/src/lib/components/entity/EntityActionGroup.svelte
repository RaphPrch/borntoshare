<script module lang="ts">
  export type EntityActionVariant = 'primary' | 'secondary' | 'probe' | 'danger' | 'danger-outline' | 'ghost';

  export type EntityActionItem = {
    key: string;
    label: string;
    icon?: string;
    variant?: EntityActionVariant;
    disabled?: boolean;
    title?: string;
    overflow?: boolean;
    ariaLabel?: string;
    onClick?: () => void;
  };
</script>

<script lang="ts">
  import { t } from '#lib/i18n/index.ts';
  
  interface Props {
    actions?: EntityActionItem[];
    ariaLabel?: any;
    align?: 'start' | 'end';
    /** Opens the « … » menu upwards (bottom of a drawer) */
    menuUp?: boolean;
  }

  let {
    actions = [],
    ariaLabel = t('Entity actions'),
    align = 'end',
    menuUp = false
  }: Props = $props();

  const buttonClass = (action: EntityActionItem): string => {
    const variant = action.variant ?? 'secondary';
    return `b2s-btn b2s-btn-${variant === 'probe' ? 'primary' : variant}`;
  };

  let visibleActions = $derived(actions.filter((action) => !action.overflow));
  let overflowActions = $derived(actions.filter((action) => action.overflow));
</script>

<div class={`b2s-action-group is-${align}`} role="toolbar" aria-label={ariaLabel}>
  {#each visibleActions as action (action.key)}
    <button
      type="button"
      class={buttonClass(action)}
      onclick={() => action.onClick?.()}
      disabled={Boolean(action.disabled)}
      title={action.title}
      aria-label={action.ariaLabel}
    >
      {#if action.icon}
        <i class={`bi ${action.icon}`} aria-hidden="true"></i>
      {/if}
      {action.label}
    </button>
  {/each}

  {#if overflowActions.length > 0}
    <details class="b2s-action-menu" class:is-up={menuUp}>
      <summary class="b2s-btn b2s-btn-secondary b2s-btn-icon" aria-label={t('More actions')}>
        <i class="bi bi-three-dots" aria-hidden="true"></i>
      </summary>

      <div class="b2s-action-menu__content" role="menu">
        {#each overflowActions as action (action.key)}
          <button
            type="button"
            class={`b2s-action-menu__item is-${action.variant ?? 'secondary'}`}
            onclick={(event) => {
              event.currentTarget.closest('details')?.removeAttribute('open');
              action.onClick?.();
            }}
            disabled={Boolean(action.disabled)}
            title={action.title}
            role="menuitem"
          >
            {#if action.icon}
              <i class={`bi ${action.icon}`} aria-hidden="true"></i>
            {/if}
            {action.label}
          </button>
        {/each}
      </div>
    </details>
  {/if}
</div>

<style>
  .b2s-action-group {
    width: 100%;
    display: flex;
    align-items: center;
    gap: 8px;
    flex-wrap: wrap;
  }

  .b2s-action-group.is-end {
    justify-content: flex-end;
  }

  .b2s-action-group.is-start {
    justify-content: flex-start;
  }

  .b2s-action-menu {
    position: relative;
  }

  .b2s-action-menu.is-up .b2s-action-menu__content {
    top: auto;
    bottom: calc(100% + 8px);
  }

  .b2s-action-menu summary {
    list-style: none;
  }

  .b2s-action-menu summary::-webkit-details-marker {
    display: none;
  }

  .b2s-action-menu__content {
    position: absolute;
    top: calc(100% + 8px);
    right: 0;
    z-index: 30;
    min-width: 190px;
    padding: 6px;
    border: 1px solid var(--b2s-color-border);
    border-radius: var(--b2s-radius-md);
    background: #fff;
    box-shadow: 0 18px 42px rgba(18, 59, 73, 0.18);
  }

  .b2s-action-menu__item {
    width: 100%;
    min-height: 38px;
    border: none;
    border-radius: var(--b2s-radius-sm);
    background: transparent;
    color: var(--b2s-color-text-strong);
    display: flex;
    align-items: center;
    gap: 8px;
    padding: 0 10px;
    font-size: var(--b2s-fs-sm);
    font-weight: 700;
    text-align: left;
  }

  .b2s-action-menu__item:hover:not(:disabled) {
    background: var(--b2s-color-surface-soft);
  }

  .b2s-action-menu__item.is-danger {
    color: var(--b2s-color-danger-strong);
  }

  .b2s-action-menu__item.is-danger:hover:not(:disabled) {
    background: var(--b2s-color-danger-soft);
  }

  .b2s-action-menu__item:disabled {
    opacity: 0.55;
    cursor: not-allowed;
  }

</style>
