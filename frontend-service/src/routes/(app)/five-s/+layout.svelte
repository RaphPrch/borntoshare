<script lang="ts">
  import type { Snippet } from 'svelte';
  import { page } from '$app/state';
  import FivesOffNotice from '#lib/components/settings/FivesOffNotice.svelte';

  let { children }: { children: Snippet } = $props();

  // Set by +layout.server.ts when the module is not usable: no 5S screen loads then
  let off = $derived((page.data as { fivesOff?: { reason: string } | null }).fivesOff ?? null);
</script>

{#if off}
  <FivesOffNotice reason={off.reason} />
{:else}
  <!-- The pages of a folder load it when they open: going to another folder from one of them (search, link)
       opens them again, or they would keep showing the folder before -->
  {#key page.params.id}
    {@render children()}
  {/key}
{/if}
