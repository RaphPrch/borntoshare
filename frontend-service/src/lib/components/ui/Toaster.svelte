<script lang="ts">
  import { fly } from "svelte/transition";
  import { flip } from "svelte/animate";
  import { dur, MOTION } from "#lib/utils/motion.ts";
  import { toast } from "#lib/stores/toast.ts";

  const icon = (type: string) => {
    switch (type) {
      case "success": return "bi-check-circle-fill";
      case "error": return "bi-x-circle-fill";
      case "warning": return "bi-exclamation-triangle-fill";
      default: return "bi-info-circle-fill";
    }
  };

  const cls = (type: string) => {
    switch (type) {
      case "success": return "text-bg-success";
      case "error": return "text-bg-danger";
      case "warning": return "text-bg-warning";
      default: return "text-bg-secondary";
    }
  };
</script>

<div class="b2s-toaster">
  {#each $toast as item (item.id)}
    <div
      class="toast show shadow-sm {cls(item.type)}"
      role="alert"
      in:fly={{ x: 32, duration: dur(MOTION.slow), opacity: 0 }}
      out:fly={{ x: 32, duration: dur(MOTION.base), opacity: 0 }}
      animate:flip={{ duration: dur(MOTION.base) }}
    >
      <div class="d-flex align-items-start">
        <div class="toast-body d-flex align-items-center gap-2" style="flex: 1">
          <i class="bi {icon(item.type)}"></i>
          <span>{item.message}</span>
          {#if item.action}
            <button type="button" class="b2s-toast-action" onclick={async () => { const action = item.action; toast.remove(item.id); await action?.run(); }}>{item.action.label}</button>
          {/if}
        </div>
      </div>
      <!-- Time left before it goes (most useful while « Undo » is offered) -->
      <span class="b2s-toast-timer" style={`animation-duration:${item.duration}ms`} aria-hidden="true"></span>
    </div>
  {/each}
</div>

<style>
  .b2s-toaster {
    position: fixed;
    top: 72px;
    right: 16px;
    z-index: 1400;
    display: flex;
    flex-direction: column;
    gap: 8px;
    max-width: 380px;
    pointer-events: none;
  }

  .b2s-toast-action {
    margin-left: auto;
    padding: 2px 8px;
    border: 0;
    border-radius: 6px;
    background: rgba(255, 255, 255, 0.22);
    color: inherit;
    font: inherit;
    font-weight: 700;
    cursor: pointer;
    white-space: nowrap;
  }

  .toast {
    position: relative;
    overflow: hidden;
    pointer-events: auto;
    border-radius: var(--b2s-radius-md);
  }

  .b2s-toast-timer {
    position: absolute;
    left: 0;
    right: 0;
    bottom: 0;
    height: 3px;
    background: rgba(255, 255, 255, 0.45);
    transform-origin: left center;
    animation: b2s-toast-timer linear forwards;
  }

  @keyframes b2s-toast-timer {
    from { transform: scaleX(1); }
    to { transform: scaleX(0); }
  }

  /* Override bootstrap-ish toast variants for dark topbar context */
  :global(.b2s-toaster .toast.text-bg-danger) {
    background: var(--b2s-color-danger);
    color: #ffffff;
    border: 1px solid var(--b2s-color-danger-strong);
  }

  :global(.b2s-toaster .toast.text-bg-danger .toast-body),
  :global(.b2s-toaster .toast.text-bg-danger i) {
    color: #ffffff;
  }

  :global(.b2s-toaster .toast.text-bg-warning) {
    background: var(--b2s-color-warning);
    color: var(--b2s-color-text-strong);
    border: 1px solid var(--b2s-color-warning-strong);
  }

  :global(.b2s-toaster .toast.text-bg-success) {
    background: var(--b2s-color-success);
    color: #ffffff;
    border: 1px solid var(--b2s-color-success-strong);
  }

  :global(.b2s-toaster .toast.text-bg-secondary) {
    background: var(--b2s-color-text-strong);
    color: #ffffff;
    border: 1px solid var(--b2s-topbar-bg);
  }
</style>
