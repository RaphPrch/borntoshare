<script lang="ts">
  import LoadingState from '#lib/components/ui/LoadingState.svelte';
  import InlineAlert from '#lib/components/ui/InlineAlert.svelte';
  import { t } from '#lib/i18n/index.ts';
  import StorageRootDrawerShell from './StorageRootDrawerShell.svelte';
  import StorageRootAssignedPrincipalCard from './StorageRootAssignedPrincipalCard.svelte';
  import SectionHeaderRow from '../ui/SectionHeaderRow.svelte';
  import ActionFooter from '../ui/ActionFooter.svelte';
  import EmptyState from '../ui/EmptyState.svelte';
  import EntityActionButton from '../entity/EntityActionButton.svelte';

  


  interface Props {
    open?: boolean;
    onClose?: () => void;
    onBrowse?: (role: 'guardian') => void;
    onSave?: () => void;
    onRemoveOwner?: (owner: Record<string, unknown>) => void;
    /** This guardian cannot remove themselves (0: no lock, for administrators) */
    lockedIdentityId?: number;
    saving?: boolean;
    loading?: boolean;
    roleTab?: 'guardian';
    draftDirty?: boolean;
    canSave?: boolean;
    unsavedChangesCount?: number;
    selectedRootLabel?: any;
    helperText?: string;
    browseDisabled?: boolean;
    errorMessage?: string | null;
    unresolvedPrincipalLabels?: string[];
    emptyTitle?: any;
    roleRows?: Array<Record<string, unknown>>;
    ownerDisplayName?: (owner: Record<string, unknown>) => string;
    ownerTypeLabel?: (owner: Record<string, unknown>) => string;
  }

  let {
    open = false,
    onClose = () => {},
    onBrowse = () => {},
    onSave = () => {},
    onRemoveOwner = () => {},
    lockedIdentityId = 0,
    saving = false,
    loading = false,
    roleTab = 'guardian',
    draftDirty = false,
    canSave = false,
    unsavedChangesCount = 0,
    selectedRootLabel = t('Storage root'),
    helperText = '',
    browseDisabled = false,
    errorMessage = null,
    unresolvedPrincipalLabels = [],
    emptyTitle = t('No guardian assigned yet'),
    roleRows = [],
    ownerDisplayName = () => t('Unknown'),
    ownerTypeLabel = () => t('User')
  }: Props = $props();

  const assignedSectionTitle = () => t('Assigned guardians');

  const unsavedLabel = () =>
    Math.max(1, Math.trunc(unsavedChangesCount || 0)) === 1
      ? '1 unsaved change'
      : t('{value} unsaved changes', { value: (Math.max(1, Math.trunc(unsavedChangesCount || 0))) });
</script>

<StorageRootDrawerShell
  iconClass="bi bi-shield-lock"
  {open}
  {onClose}
  title={t('Guardians')}
  subtitle={selectedRootLabel}
  ariaLabelledby="sr-governance-drawer-title"
  size="lg"
  rootClass="governance-drawer-shell"
  showFooter={true}
>
  <div class="governance-drawer">
    <div class="governance-drawer__supporting-block">
      <p class="governance-drawer__supporting-line">{t('Manage governance owners')}</p>
    </div>

    <div
      id="sr-governance-assigned-section"
      class="governance-drawer__section"
      role="tabpanel"
      aria-label={t('Assigned guardians')}
    >
      <SectionHeaderRow title={assignedSectionTitle()} count={roleRows.length} compact={true}>
        {#snippet actions()}
              
            <EntityActionButton
              variant="primary"
              icon="bi-search"
              label={t('Browse directory')}
              className="governance-drawer__browse"
              disabled={browseDisabled}
              onClick={() => onBrowse(roleTab)}
            />
          
              {/snippet}
      </SectionHeaderRow>

      <p class="governance-drawer__helper">{helperText}</p>

      {#if errorMessage}
        <InlineAlert tone="error">{errorMessage}</InlineAlert>
      {/if}

      {#if unresolvedPrincipalLabels.length > 0}
        <InlineAlert
          tone="warning"
          class="governance-drawer__warning"
          title={t('{unresolvedPrincipalLabelsCount} selected identit{value} not resolved. You can still save resolved assignments.', { unresolvedPrincipalLabelsCount: unresolvedPrincipalLabels.length, value: (unresolvedPrincipalLabels.length > 1 ? 'ies were' : 'y was') })}
        >
          <ul>
            {#each unresolvedPrincipalLabels.slice(0, 6) as label}
              <li>{label}</li>
            {/each}
            {#if unresolvedPrincipalLabels.length > 6}
              <li>{t('+{value} more', { value: (unresolvedPrincipalLabels.length - 6) })}</li>
            {/if}
          </ul>
        </InlineAlert>
      {/if}

      {#if loading && roleRows.length === 0}
        <LoadingState block>{t('Loading assignments…')}</LoadingState>
      {:else if roleRows.length === 0}
        <div class="governance-drawer__empty">
          <EmptyState
            iconClass="bi bi-shield"
            title={emptyTitle}
            description={helperText}
          />
        </div>
      {:else}
        {#if loading}
          <div class="governance-drawer__loading governance-drawer__loading--inline" role="status" aria-live="polite">
            {t('Refreshing assignments…')}
          </div>
        {/if}
        <div class="governance-drawer__list">
          {#each roleRows as owner (`${roleTab}-${Number(owner?.identity_id ?? 0)}`)}
            <StorageRootAssignedPrincipalCard
              {owner}
              {saving}
              removeLocked={lockedIdentityId > 0 && Number(owner?.identity_id ?? 0) === lockedIdentityId}
              {ownerDisplayName}
              {ownerTypeLabel}
              onRemove={onRemoveOwner}
            />
          {/each}
        </div>
      {/if}
    </div>
  </div>

  {#snippet footer()}
  
      <div class="governance-drawer__footer">
        <ActionFooter
          infoText={draftDirty ? unsavedLabel() : null}
          showInfoDot={draftDirty}
        >
          <EntityActionButton variant="secondary" label={t('Cancel')} disabled={saving} onClick={onClose} />
          <EntityActionButton
            variant="primary"
            label={saving ? t('Saving…') : t('Save changes')}
            icon={saving ? 'bi-arrow-repeat' : 'bi-check2'}
            busy={saving}
            disabled={saving || !canSave}
            onClick={onSave}
          />
        </ActionFooter>
      </div>
    
  {/snippet}
</StorageRootDrawerShell>

<style>
  :global(.governance-drawer-shell .b2s-entity-drawer__header) {
    padding: 28px 32px 0;
    border-bottom: none;
  }

  :global(.governance-drawer-shell .b2s-entity-drawer__header-copy h2) {
    font-size: clamp(1.45rem, 2.2vw, 1.7rem);
    line-height: 1.12;
    letter-spacing: -0.01em;
  }

  :global(.governance-drawer-shell .b2s-entity-drawer__header-copy p) {
    margin-top: 7px;
    font-size: var(--b2s-fs-lg);
    font-weight: 650;
    color: var(--b2s-color-text-strong);
  }

  :global(.governance-drawer-shell .b2s-entity-drawer__body) {
    padding: 0 0 8px;
  }

  :global(.governance-drawer-shell .b2s-entity-drawer__footer) {
    padding: 16px 32px 24px;
  }

  .governance-drawer {
    padding: 0 32px;
  }

  .governance-drawer__supporting-block {
    margin-top: 6px;
  }

  .governance-drawer__supporting-line {
    margin: 0;
    font-size: var(--b2s-fs-sm);
    line-height: 1.45;
    color: var(--b2s-color-text-muted);
  }

  .governance-drawer__section {
    padding-top: 26px;
  }

  :global(.governance-drawer__browse) {
    height: 46px;
    border-radius: var(--b2s-radius-md);
    padding-inline: 20px;
    white-space: nowrap;
    flex: 0 0 auto;
  }

  .governance-drawer__helper {
    margin: 12px 0 0;
    font-size: var(--b2s-fs-md);
    line-height: 1.45;
    color: var(--b2s-color-text-muted, var(--b2s-color-text-muted));
    max-width: 52ch;
  }

  :global(.governance-drawer__warning) {
    margin-top: 14px;
  }

  :global(.governance-drawer__warning ul) {
    margin: 4px 0 0;
    padding-left: 18px;
  }

  .governance-drawer__loading {
    margin-top: 16px;
    color: var(--b2s-color-text-muted, var(--b2s-color-text-muted));
    font-size: var(--b2s-fs-md);
  }

  .governance-drawer__loading--inline {
    margin-top: 12px;
    font-size: var(--b2s-fs-sm);
  }

  .governance-drawer__empty {
    margin-top: 16px;
  }

  .governance-drawer__list {
    margin-top: 16px;
    display: grid;
    gap: 12px;
    max-height: min(50vh, 560px);
    overflow: auto;
    padding-right: 4px;
  }

  .governance-drawer__footer {
    gap: 16px;
  }

</style>
