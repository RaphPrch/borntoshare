<script lang="ts">
  import TreeNode from './TreeNode.svelte';
  import { t } from '#lib/i18n/index.ts';
  import type { IdentityTreeNode } from '../../types/identity-browser';

  interface Props {
    node: IdentityTreeNode;
    level?: number;
    activeDn?: string | null;
    expandedDns?: Set<string>;
    loadingDns?: Set<string>;
    onToggle?: (change: { dn: string; expanded: boolean }) => void;
    onSelect?: (dn: string) => void;
  }

  let { node, level = 0, activeDn = null, expandedDns = new Set(), loadingDns = new Set(), onToggle, onSelect }: Props = $props();

  let isExpanded = $derived(expandedDns.has(node.dn));
  let isLoading = $derived(loadingDns.has(node.dn));
  let isActive = $derived(activeDn === node.dn);
  let isFolder = $derived(String(node?.type ?? 'ou').toLowerCase() !== 'group');

  function toggleNode() {
    if (!node?.dn) return;
    onToggle?.({ dn: node.dn, expanded: !isExpanded });
  }

  function selectNode() {
    if (!node?.dn) return;
    onSelect?.(node.dn);
  }
</script>

<div class="idb-tree-node-wrap">
  <div class={`idb-tree-node ${isActive ? 'is-active' : ''}`} style={`padding-left:${6 + level * 16}px;`}>
    {#if node.has_children}
      <button class="idb-tree-toggle" type="button" onclick={toggleNode} aria-label={t('Toggle node')}>
        {#if isLoading}
          <span class="b2s-spinner" aria-hidden="true"></span>
        {:else}
          <i class={`bi ${isExpanded ? 'bi-chevron-down' : 'bi-chevron-right'}`}></i>
        {/if}
      </button>
    {:else}
      <span class="idb-tree-leaf-dot" aria-hidden="true"></span>
    {/if}

    <button type="button" class="idb-tree-select" onclick={selectNode}>
      <i class={`bi ${isFolder ? (isExpanded ? 'bi-folder2-open' : 'bi-folder2') : 'bi-folder'}`}></i>
      <span class="idb-tree-label text-truncate">{node.name}</span>
    </button>
  </div>

  {#if isExpanded && Array.isArray(node.children) && node.children.length > 0}
    {#each node.children as child (child.dn)}
      <TreeNode
        node={child}
        level={level + 1}
        {activeDn}
        {expandedDns}
        {loadingDns}
        {onToggle}
        {onSelect}
      />
    {/each}
  {/if}
</div>

<style>
  .idb-tree-node {
    min-height: 32px;
    border-radius: 8px;
    width: 100%;
    border: 0;
    background: transparent;
    color: var(--idb-text, var(--b2s-color-text-strong));
    display: flex;
    align-items: center;
    gap: 10px;
    padding-right: 10px;
    font-size: var(--b2s-fs-md);
    text-align: left;
  }

  .idb-tree-node:hover {
    background: var(--idb-hover-bg, var(--b2s-color-surface-muted));
  }

  .idb-tree-node.is-active {
    background: var(--b2s-accent-soft);
    box-shadow: inset 3px 0 0 var(--b2s-topbar-bg);
    font-weight: 600;
  }

  .idb-tree-node :global(.bi-folder2),
  .idb-tree-node :global(.bi-folder2-open) {
    color: var(--b2s-color-warning);
  }

  .idb-tree-toggle {
    border: 0;
    background: transparent;
    color: var(--b2s-color-text-faint);
    font-size: 11px;
    padding: 0;
    width: 20px;
    height: 20px;
    display: inline-flex;
    align-items: center;
    justify-content: center;
    flex: 0 0 20px;
  }

  .idb-tree-leaf-dot {
    width: 20px;
    color: var(--idb-text-muted, var(--b2s-color-text-muted));
    display: inline-flex;
    align-items: center;
    justify-content: center;
    flex: 0 0 20px;
  }

  .idb-tree-label {
    font-size: var(--b2s-fs-sm);
    font-weight: 500;
  }

  .idb-tree-select {
    border: 0;
    background: transparent;
    color: inherit;
    display: inline-flex;
    align-items: center;
    gap: 10px;
    padding: 0;
    margin: 0;
    width: 100%;
    min-width: 0;
    text-align: left;
    cursor: pointer;
  }

  .idb-tree-select:focus-visible {
    outline: none;
    box-shadow: var(--b2s-focus-ring);
    border-radius: var(--b2s-radius-sm);
  }
</style>
