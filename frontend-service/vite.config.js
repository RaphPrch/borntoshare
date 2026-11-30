import adapter from '@sveltejs/adapter-node';
import { vitePreprocess } from '@sveltejs/vite-plugin-svelte';
import { sveltekit } from '@sveltejs/kit/vite';
import { defineConfig } from 'vite';
import path from 'path';

/** @type {import('@sveltejs/kit').Csp.Directives} */
const CSP = {
  'default-src': ['self'],
  'script-src': ['self'],
  'img-src': ['self', 'data:', 'blob:'],
  'font-src': ['self', 'data:'],
  'connect-src': ['self'],
  'object-src': ['none'],
  'base-uri': ['self'],
  'form-action': ['self'],
  'frame-ancestors': ['none'],
  'report-uri': ['/csp-report']
};

export default defineConfig({
  plugins: [
    // SvelteKit 3: the former svelte.config.js lives here (SvelteKit and vite-plugin-svelte options side by side)
    sveltekit({
      preprocess: vitePreprocess(),

      onwarn: (warning, handler) => {
        const ignoredCodes = new Set([
          'a11y_label_has_associated_control',
          'a11y_click_events_have_key_events',
          'a11y_consider_explicit_label',
          'a11y_role_supports_aria_props'
        ]);

        if (ignoredCodes.has(warning?.code)) return;
        handler(warning);
      },

      // Svelte 5 runes everywhere: a component written the former way (export let, $:, slots) no longer compiles.
      // (No third-party Svelte library in the app; one written the former way would need an exception here.)
      compilerOptions: { runes: true },

      // CSRF: SvelteKit only accepts form POSTs whose Origin matches the app origin,
      // which adapter-node takes from the ORIGIN env var (see podman-compose.yml).
      adapter: adapter(),
      // Content-Security-Policy: scripts of the app only (SvelteKit adds a nonce to the ones it inlines), nothing
      // from elsewhere, and never shown in a frame. Styles allow inline: Svelte writes style="…" attributes.
      // Every violation is reported to /csp-report (logged by the BFF): a blocked injection leaves a trace.
      // reportOnly tries a stricter policy without enforcing it: no injected <style> element (style="…" still
      // allowed); once the reports stay empty, it replaces 'style-src' here.
      csp: {
        mode: 'auto',
        directives: { ...CSP, 'style-src': ['self', 'unsafe-inline'] },
        // (frame-ancestors is ignored by the browsers in a report-only policy: left out)
        reportOnly: { ...CSP, 'frame-ancestors': undefined, 'style-src-elem': ['self'], 'style-src-attr': ['unsafe-inline'] }
      }
    })
  ],

  build: {
    rollupOptions: {
      onwarn(warning, warn) {
        const isAdapterNodeUnusedImport =
          warning?.code === 'UNUSED_EXTERNAL_IMPORT' &&
          String(warning?.message ?? '').includes('try_get_request_store') &&
          String(warning?.message ?? '').includes('.svelte-kit/adapter-node/index.js');

        if (isAdapterNodeUnusedImport) return;
        warn(warning);
      }
    }
  },

  server: {
    port: 3000,
    strictPort: true
  },

  resolve: {
    alias: {
      // Alias global vers routes/(app)
      $appRoutes: path.resolve('src/routes/(app)'),

      // Alias spécifique storage-roots (optionnel mais très utile)
      $storageRoots: path.resolve('src/routes/(app)/storage-roots')
    }
  }
});
