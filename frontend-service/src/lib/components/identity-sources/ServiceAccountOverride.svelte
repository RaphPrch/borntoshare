<script lang="ts">
  

  import { t } from '#lib/i18n/index.ts';
  import FieldError from '#lib/components/ui/FieldError.svelte';
  import type { ServiceAccountDraft } from '#lib/utils/service-accounts.ts';

  
  interface Props {
    idPrefix: string;
    icon: string;
    title: string;
    description: string;
    draft: ServiceAccountDraft;
    showErrors?: boolean;
    placeholder?: string;
    /** Probe the directory with this account; null hides the button */
    onTest?: (() => Promise<boolean>) | null;
  }

  let {
    idPrefix,
    icon,
    title,
    description,
    draft = $bindable(),
    showErrors = false,
    placeholder = 'svc-account@example.test',
    onTest = null
  }: Props = $props();

  let testState: 'idle' | 'running' | 'ok' | 'failed' = $state('idle');
  // The result is for the account tested: a new DN or password needs a new test
  let draftKey = $derived(`${draft.bind_dn}|${draft.password}`);
  let testedKey = $state('');
  $effect.pre(() => {
    if (testState !== 'idle' && testState !== 'running' && draftKey !== testedKey) testState = 'idle';
  });
  let canTest = $derived(!!onTest && !!draft.bind_dn.trim() && (!!draft.password.trim() || draft.has_password));

  async function runTest() {
    if (!onTest || testState === 'running') return;
    testState = 'running';
    testedKey = draftKey;
    try {
      testState = (await onTest()) ? 'ok' : 'failed';
    } catch {
      testState = 'failed';
    }
  }

  let showPassword = $state(false);
</script>

<div class="sa" class:sa--on={draft.dedicated}>
  <div class="sa-head">
    <span class="sa-icon"><i class={`bi ${icon}`} aria-hidden="true"></i></span>
    <span class="sa-copy">
      <strong>{title}</strong>
      <small>
        {draft.dedicated ? description : t('Uses the main service account.')}
      </small>
    </span>
    <label class="sa-toggle" for={`${idPrefix}-dedicated`}>
      <span>{t('Dedicated account')}</span>
      <input id={`${idPrefix}-dedicated`} class="cap-switch" type="checkbox" bind:checked={draft.dedicated} />
    </label>
  </div>

  {#if draft.dedicated}
    <div class="sa-fields">
      <div class="sa-field">
        <label for={`${idPrefix}-bind-dn`}>{t('Bind DN')}</label>
        <input id={`${idPrefix}-bind-dn`} bind:value={draft.bind_dn} {placeholder} autocomplete="off" />
        {#if showErrors && !draft.bind_dn.trim()}
          <FieldError>{t('Required')}</FieldError>
        {/if}
      </div>
      <div class="sa-field">
        <label for={`${idPrefix}-password`}>{t('Bind password')}</label>
        <div class="b2s-input-with-action">
          <input
            id={`${idPrefix}-password`}
            type={showPassword ? 'text' : 'password'}
            bind:value={draft.password}
            autocomplete="new-password"
            placeholder={draft.has_password ? t('Unchanged') : ''}
          />
          <button
            class="b2s-input-action"
            type="button"
            aria-label={showPassword ? t('Hide password') : t('Show password')}
            onclick={() => (showPassword = !showPassword)}
          >
            <i class={`bi ${showPassword ? 'bi-eye-slash' : 'bi-eye'}`} aria-hidden="true"></i>
          </button>
        </div>
        {#if showErrors && !draft.password.trim() && !draft.has_password}
          <FieldError>{t('Required')}</FieldError>
        {:else if draft.has_password && !draft.password}
          <span class="sa-hint">{t('A password is stored. Leave empty to keep it.')}</span>
        {/if}
      </div>
      {#if onTest}
        <div class="sa-test">
          <button type="button" class="b2s-btn b2s-btn-secondary b2s-btn-sm" disabled={!canTest || testState === 'running'} onclick={runTest}>
            <i class={`bi ${testState === 'running' ? 'bi-hourglass-split' : 'bi-activity'}`} aria-hidden="true"></i>
            {testState === 'running' ? t('Testing…') : t('Test this account')}
          </button>
          {#if testState === 'ok'}
            <span class="sa-result is-ok"><i class="bi bi-check-circle-fill" aria-hidden="true"></i> {t('Connection validated.')}</span>
          {:else if testState === 'failed'}
            <span class="sa-result is-err"><i class="bi bi-x-circle-fill" aria-hidden="true"></i> {t('Connection failed')}</span>
          {/if}
        </div>
      {/if}
    </div>
  {/if}
</div>

<style>
  .sa {
    border: 1px solid var(--b2s-color-border-soft);
    border-radius: var(--b2s-radius-sm);
    background: var(--b2s-color-surface);
    padding: 10px 12px;
  }

  .sa--on {
    border-color: var(--b2s-accent-border);
    background: var(--b2s-color-surface-soft);
  }

  .sa-head {
    display: grid;
    grid-template-columns: auto 1fr auto;
    gap: 10px;
    align-items: center;
  }

  .sa-icon {
    width: 28px;
    height: 28px;
    display: inline-flex;
    align-items: center;
    justify-content: center;
    border-radius: var(--b2s-radius-sm);
    background: var(--b2s-color-info-soft);
    color: var(--b2s-accent);
  }

  .sa-copy {
    min-width: 0;
  }

  .sa-copy strong,
  .sa-copy small {
    display: block;
  }

  .sa-copy strong {
    color: var(--b2s-color-heading);
    font-size: var(--b2s-fs-xs);
    font-weight: 700;
  }

  .sa-copy small {
    margin-top: 2px;
    color: var(--b2s-color-text-muted);
    font-size: var(--b2s-fs-xs);
  }

  .sa-toggle {
    display: inline-flex;
    align-items: center;
    gap: 8px;
    font-size: var(--b2s-fs-xs);
    color: var(--b2s-color-text-strong);
    cursor: pointer;
    white-space: nowrap;
  }

  .sa-fields {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 10px;
    margin-top: 10px;
  }

  .sa-field {
    display: flex;
    flex-direction: column;
    gap: 4px;
    min-width: 0;
  }

  .sa-field label {
    font-size: var(--b2s-fs-xs);
    font-weight: 600;
    color: var(--b2s-color-text-strong);
  }

  /* Same field as the rest of the identity source forms */
  .sa-field input {
    width: 100%;
    height: 38px;
    padding: 0 12px;
    border: 1px solid var(--b2s-color-border-soft);
    border-radius: var(--b2s-radius-sm);
    background: var(--b2s-color-surface);
    color: var(--b2s-color-heading);
    font-size: var(--b2s-fs-sm);
    outline: 0;
  }

  .sa-field input:focus {
    border-color: var(--b2s-accent-vivid);
    box-shadow: 0 0 0 3px rgba(7, 156, 156, 0.12);
  }

  .sa-field :global(.b2s-input-with-action input) {
    padding-right: 44px;
  }

  .sa-test {
    grid-column: 1 / -1;
    display: flex;
    align-items: center;
    gap: 10px;
  }

  .sa-result {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    font-size: var(--b2s-fs-xs);
  }

  .sa-result.is-ok {
    color: var(--b2s-color-success-strong);
  }

  .sa-result.is-err {
    color: var(--b2s-color-danger-strong);
  }

  .sa-hint {
    font-size: var(--b2s-fs-xs);
    color: var(--b2s-color-text-muted);
  }





</style>
