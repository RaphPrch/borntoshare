<script lang="ts">
  import { untrack } from 'svelte';

  import { t } from '#lib/i18n/index.ts';

  import LoginForm from '#lib/components/auth/LoginForm.svelte';
  import ErrorNotice from '#lib/components/ui/ErrorNotice.svelte';

  import { notifyError, toAppError, type AppError } from '#lib/errors/index.ts';
  import { logAppError } from '#lib/logging/index.ts';

  interface Props {
    data: {
    form?: Record<string, unknown>;
    ssoProviders?: { id: number; label: string }[];
    ssoError?: string | null;
    redirectTo?: string | null;
    closedForInactivity?: boolean;
  };
  }

  let { data }: Props = $props();


  // Error normalisée pour affichage inline
  let pageError = $state<AppError | null>(null);

  /**
   * SvelteKit expose les failures d’actions via data.form
   * On les transforme UNE fois en UiError
   */
  // Refused SSO sign-in (back from Keycloak): English message from the server, shown once
  let ssoShown = $state(false);
  $effect.pre(() => {
    if (data?.ssoError && !ssoShown) {
      ssoShown = true;
      const appError = toAppError(t(String(data.ssoError)), { source: 'auth' });
      pageError = appError;
      untrack(() => notifyError(appError));
    }
  });

  $effect.pre(() => {
    if (data?.form?.error) {
      // The server action returns English messages: translate them for display
      const appError = toAppError(t(String(data.form.error)), { source: 'auth' });
      pageError = appError;
      untrack(() => {
        logAppError(appError, { action: 'login.page.form_error' });
        notifyError(appError);
      });
    } else if (!data?.ssoError) {
      pageError = null;
    }
  });
</script>

<svelte:head>
  <title>{t('Sign in')} · BornToShare</title>
</svelte:head>

<LoginForm
  form={data.form ?? {}}
  ssoProviders={data.ssoProviders ?? []}
  redirectTo={data.redirectTo ?? null}
>
  {#if data.closedForInactivity && !data.form}
    <p class="closed-notice" role="status">
      <i class="bi bi-clock-history" aria-hidden="true"></i>
      {t('Your session was closed after a period of inactivity. Sign in to continue.')}
    </p>
  {/if}

  <!-- Persistent error under the form -->
  <ErrorNotice error={pageError} />
</LoginForm>

<style>
  .closed-notice {
    display: flex;
    gap: 8px;
    margin: 12px 0 0;
    padding: 10px 12px;
    border-radius: var(--b2s-radius-md);
    background: var(--b2s-accent-soft);
    font-size: 13px;
  }
</style>
