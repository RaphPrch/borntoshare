<script lang="ts">
  

  import InlineAlert from '#lib/components/ui/InlineAlert.svelte';
  import { t } from '#lib/i18n/index.ts';
  import Drawer from "#lib/components/ui/Drawer.svelte";
  import UnsavedChangesDialog from '#lib/components/ui/UnsavedChangesDialog.svelte';
  import EntityActionButton from "#lib/components/entity/EntityActionButton.svelte";
  import ZoneFormFields from "#lib/components/zones/ZoneFormFields.svelte";

  import type { ZoneOverview } from "#lib/api/zones.ts";


  interface Props {
    open: boolean;
    zone: ZoneOverview | null;
    mode: "create" | "edit" | "delete";
    onClose: () => void;
    onSubmit: (payload: any) => Promise<void> | void;
    onDelete: () => Promise<void> | void;
  }

  let {
    open,
    zone,
    mode,
    onClose,
    onSubmit,
    onDelete
  }: Props = $props();

  let form = $state({
    name: "",
    code: "",
    description: "",
  });

  let busy = $state(false);
  let closeConfirmOpen = $state(false);

  let saved = $derived(mode === "create" ? { name: "", code: "", description: "" } : { name: zone?.name ?? "", code: zone?.code ?? "", description: zone?.description ?? "" });
  let isDirty = $derived(mode !== "delete" && JSON.stringify(form) !== JSON.stringify(saved));

  function requestClose() {
    if (busy) return;
    if (isDirty) closeConfirmOpen = true;
    else onClose();
  }
  let errorMsg: string | null = $state(null);

  $effect.pre(() => {
    if (mode === "create") {
      errorMsg = null;
      form = {
        name: "",
        code: "",
        description: "",
      };
    }
  });

  $effect.pre(() => {
    if (zone && mode !== "create") {
      errorMsg = null;
      form = {
        name: zone.name ?? "",
        code: zone.code ?? "",
        description: zone.description ?? "",
      };
    }
  });

  let drawerTitle =
    $derived(mode === "create"
      ? t('Create zone')
      : mode === "edit"
        ? t('Edit zone')
        : t('Delete zone'));
  let drawerSubtitle =
    $derived(mode === "delete"
      ? t('This action is permanent.')
      : mode === "create"
        ? t('Define the zone identity and default governance context.')
        : String((zone as any)?.name ?? (zone as any)?.zone_name ?? '') || t('Update the zone identity and default governance context.'));
  let confirmLabel =
    $derived(mode === "delete"
      ? t('Delete')
      : mode === "create"
        ? t('Create')
        : t('Save changes'));
  let busyLabel =
    $derived(mode === "delete"
      ? t('Deleting...')
      : mode === "create"
        ? t('Creating...')
        : t('Saving...'));

  async function submit() {
    errorMsg = null;

    busy = true;
    try {
      await onSubmit({
        ...form,
        code: form.code?.trim() || null,
        description: form.description?.trim() || null,
      });
    } catch (e) {
      errorMsg = e?.message ?? t('Operation failed');
    } finally {
      busy = false;
    }
  }

  async function confirmDelete() {
    errorMsg = null;
    busy = true;

    try {
      await onDelete();
    } catch (e) {
      errorMsg = e?.message ?? t('Delete failed');
    } finally {
      busy = false;
    }
  }

  const confirm = () => {
    if (busy) return;
    if (mode === "delete") {
      void confirmDelete();
      return;
    }
    void submit();
  };
</script>

<Drawer
  closeOnBackdrop={false}
  closeOnEscape={false}
  {open}
  title={drawerTitle}
  subtitle={drawerSubtitle}
  iconClass="bi bi-diagram-2"
  onClose={requestClose}
  ariaLabelledby="zone-form-drawer-title"
  rootClass="zone-form-drawer"
  showFooter={true}
>
  <div class="zone-form-drawer__content">
    {#if mode === "delete"}
      <InlineAlert tone="warning" title={t('Deleting a zone has consequences')} class="zone-form-drawer__warning">
        <p>{t('Deleting this zone is irreversible.')}</p>

        <ul>
          <li>{t('The zone will be permanently removed')}</li>
          <li>{t('Associated links will be deleted')}</li>
        </ul>

        <div class="zone-form-drawer__safe-notes">
          <strong>{t('Will NOT be affected:')}</strong>
          <ul>
            <li>{t('No storage data will be modified')}</li>
          </ul>
        </div>
      </InlineAlert>
    {:else}
      <ZoneFormFields bind:form mode={mode} />
    {/if}

    {#if errorMsg}
      <InlineAlert tone="error">{errorMsg}</InlineAlert>
    {/if}
  </div>

  {#snippet footer()}
  
      <div class="zone-form-drawer__actions">
        <EntityActionButton variant="secondary" label={t('Cancel')} disabled={busy} onClick={requestClose} />
        <EntityActionButton
          variant={mode === "delete" ? "danger" : "primary"}
          icon={busy ? "bi-arrow-repeat" : mode === "delete" ? "bi-trash" : "bi-check2"}
          busy={busy}
          label={busy ? busyLabel : confirmLabel}
          disabled={busy}
          onClick={confirm}
        />
      </div>
    
  {/snippet}
</Drawer>

<UnsavedChangesDialog open={closeConfirmOpen} onKeepEditing={() => (closeConfirmOpen = false)} onDiscard={() => { closeConfirmOpen = false; onClose(); }} />

<style>
  .zone-form-drawer__content {
    display: grid;
    gap: 14px;
  }

  .zone-form-drawer__content :global(.zone-form-drawer__warning .b2s-inline-alert__text) {
    display: grid;
    gap: 10px;
  }

  .zone-form-drawer__content :global(.zone-form-drawer__warning p),
  .zone-form-drawer__content :global(.zone-form-drawer__warning ul) {
    margin: 0;
  }

  .zone-form-drawer__safe-notes {
    border-radius: var(--b2s-radius-md);
    background: var(--b2s-color-surface);
    padding: 10px 12px;
    color: var(--b2s-color-text-soft);
  }

  .zone-form-drawer__safe-notes strong {
    display: block;
    margin-bottom: 6px;
    color: var(--b2s-color-text-strong);
  }

  .zone-form-drawer__actions {
    width: 100%;
    display: flex;
    align-items: center;
    justify-content: flex-end;
    gap: 10px;
    flex-wrap: wrap;
  }
</style>
