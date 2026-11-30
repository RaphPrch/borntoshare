<script lang="ts">
  // =========================================================
  // BornToShare – Global App Layout (V1.6 – STABLE)
  // =========================================================

  // =========================================================
  // BornToShare – Global CSS (single entry-point)
  // Goal: 1 tokens file + 1 global stylesheet, fewer imports.
  // =========================================================

  // 1️⃣ Design tokens (single source of truth)
  import "@fontsource-variable/geist";
  import "@fontsource-variable/geist-mono";
  import "#lib/styles/tokens.css";

  // 2️⃣ Bootstrap (kept for grid/utilities only)
  import "#lib/styles/bootstrap-subset.css";
  import "#lib/styles/bootstrap-icons.min.css";
  import "#lib/styles/modals.css";

  // 3️⃣ BornToShare global stylesheet (merged)
  import "#lib/styles/layout.css";
  import "#lib/styles/app.css";
  import "#lib/styles/signal.css";
  import "#lib/styles/buttons.css";
  import "#lib/styles/storage-roots.css";
  // 4️⃣ v2 interface: shared pieces of the reworked screens, last so that they win
  import "#lib/styles/v2.css";

  import { page, updated } from "$app/state";
  import { afterNavigate, invalidate, onNavigate } from "$app/navigation";
  import { onDestroy, onMount } from "svelte";
  import { connectLive, live, onLiveChange } from "#lib/stores/live.ts";
  import UnsavedChangesDialog from "#lib/components/ui/UnsavedChangesDialog.svelte";
  import { unsavedPrompt } from "#lib/utils/unsaved.ts";
  import { installCopyOnClick } from "#lib/utils/copy-on-click.ts";
  import { reducedMotion } from "#lib/utils/motion.ts";
  import { pageTitle } from "#lib/utils/page-title.ts";
  import { t } from "#lib/i18n/index.ts";
  import { toast } from "#lib/stores/toast.ts";

  import Toaster from "#lib/components/ui/Toaster.svelte";
  import InlineAlert from "#lib/components/ui/InlineAlert.svelte";
  import { toUiAppError } from "#lib/errors/index.ts";
  import SessionIdleBanner from "#lib/components/layout/SessionIdleBanner.svelte";
  import TopProgress from "#lib/components/ui/TopProgress.svelte";
  import AppHeader from "#lib/components/layout/AppHeader.svelte";
  import ContextBar from "#lib/components/layout/ContextBar.svelte";
  import { bootstrapFrontendCore } from "#lib/bootstrap.client.ts";

  // ---------------------------------------------------------
  // Data from layout.server.ts
  
  interface Props {
    // ---------------------------------------------------------
    data: {
    me: {
      id: number;
      username?: string;
      display_name?: string;
      email?: string;
    };
    banner?: { message?: string; tone?: string } | null;
    topbarAlertsCount?: number;
    topbarCriticalAlerts?: number;
    navigation?: {
      canSeeStorageRoots?: boolean;
      canSeeObservability?: boolean;
      canSeeAdmin?: boolean;
      guardianRootIds?: number[];
      features?: string[];
    };
    theme: string;
  };
    children?: import('svelte').Snippet;
  }

  let { data, children }: Props = $props();

  // A component that fails while it renders: only the page shows the error (header and menu stay), it is logged,
  // and the next navigation starts afresh
  let resetPage: (() => void) | null = null;
  function pageFailed(error: unknown, reset: () => void) {
    resetPage = reset;
    toUiAppError(error, t("This page could not be shown."), "ui", { action: "ui.render", route: page.url.pathname });
  }
  afterNavigate(() => {
    const reset = resetPage;
    resetPage = null;
    reset?.();
  });

  bootstrapFrontendCore();

  // No side menu: the top bar (☰, search, tasks, account), then where you are and the tabs of the page
  let admin = $derived(data.navigation?.canSeeAdmin === true);
  let staff = $derived(admin || data.navigation?.canSeeStorageRoots === true);

  // Live updates (/live): badges, bell, tasks; the pages whose data moved reload it themselves
  const stops: Array<() => void> = [];
  onMount(() => {
    stops.push(installCopyOnClick());
    stops.push(connectLive());
    stops.push(onLiveChange((s) => s.requestsStamp, () => void invalidate("b2s:requests")));
    stops.push(onLiveChange((s) => s.alertsStamp, () => void invalidate("b2s:alerts")));
  });
  onDestroy(() => stops.splice(0).forEach((stop) => stop()));

  // A new version was deployed (SvelteKit checks on navigation, on focus and every hour): said once, with a reload.
  // The next navigation reloads the page anyway; this lets the user finish what they are typing first.
  let newVersionSaid = false;
  $effect(() => {
    if (!updated.current || newVersionSaid) return;
    newVersionSaid = true;
    toast.info(t("A new version of BornToShare is available."), { duration: 60000, action: { label: t("Reload"), run: () => location.reload() } });
  });

  // Page change between sections (Folders → Servers…): the main area cross-fades (View Transitions).
  // Within a section (another folder, ?selected=…) the workspace animates its own content instead.
  const section = (path: string) => {
    const parts = path.split("/").filter(Boolean);
    return parts.slice(0, parts[0] === "admin" ? 2 : 1).join("/");
  };
  onNavigate((navigation) => {
    if (typeof document === "undefined" || !("startViewTransition" in document) || reducedMotion()) return;
    const from = navigation.from?.url.pathname ?? "";
    const to = navigation.to?.url.pathname ?? "";
    if (!to || section(from) === section(to)) return;
    return new Promise<void>((resolve) => {
      (document as Document & { startViewTransition: (run: () => Promise<void>) => unknown }).startViewTransition(async () => {
        resolve();
        await navigation.complete;
      });
    });
  });
</script>

<svelte:head>
  <title>{pageTitle(page.url.pathname, $live.pending ?? Number(data.topbarAlertsCount ?? 0))}</title>
</svelte:head>

<div class="b2s-app-root">
  <AppHeader
    user={data.me}
    permissions={data.navigation}
    alertsCount={Number(data.topbarAlertsCount ?? 0)}
    criticalAlertsCount={Number(data.topbarCriticalAlerts ?? 0)}
    currentPath={page.url.pathname}
  />
  <ContextBar currentPath={page.url.pathname} {admin} {staff} features={data.navigation?.features ?? []} />
  <main class="b2s-app-main">
    {#if data.banner}
      <div class="b2s-banner is-{data.banner.tone ?? 'info'}" role="status"><i class="bi bi-megaphone" aria-hidden="true"></i>{data.banner.message}</div>
    {/if}
    <svelte:boundary onerror={pageFailed}>
      {@render children?.()}
      {#snippet failed(_error, reset)}
        <InlineAlert tone="error" title={t("This page could not be shown.")}>
          {t("The error was recorded. Try again, or reload the page.")}
          {#snippet actions()}
            <button type="button" class="b2s-btn b2s-btn-secondary" onclick={() => { resetPage = null; reset(); }}>{t("Try again")}</button>
            <button type="button" class="b2s-btn b2s-btn-ghost" onclick={() => location.reload()}>{t("Reload")}</button>
          {/snippet}
        </InlineAlert>
      {/snippet}
    </svelte:boundary>
  </main>
</div>

<UnsavedChangesDialog open={$unsavedPrompt.open} impact={t("The edits made on this page will be lost.")}
  onKeepEditing={() => unsavedPrompt.set({ open: false, discard: null })} onDiscard={() => $unsavedPrompt.discard?.()} />
<SessionIdleBanner />
<Toaster />
<TopProgress />

<style>
  /* Top bar, context bar, the page (whole width), the recent tasks at the bottom */
  .b2s-app-root { flex-direction: column; }
  .b2s-banner { display: flex; align-items: center; gap: 10px; margin: 16px 28px 0; padding: 10px 16px; border-radius: var(--b2s-radius-md); font-size: var(--b2s-fs-sm); font-weight: 500; }
  .b2s-banner.is-info { background: var(--b2s-color-info-soft); color: var(--b2s-color-info-strong); }
  .b2s-banner.is-warning { background: var(--b2s-color-warning-soft); color: var(--b2s-color-warning-strong); }
  .b2s-banner.is-danger { background: var(--b2s-color-danger-soft); color: var(--b2s-color-danger-strong); }
</style>
