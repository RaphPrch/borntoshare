<script lang="ts">
  import { t } from '#lib/i18n/index.ts';
  import InlineAlert from '#lib/components/ui/InlineAlert.svelte';
  import { formatDate, formatDateTime } from '#lib/utils/format.ts';
  import type { InstallationInfo } from '#lib/api/infrastructure.ts';

  interface Props {
    /**
     * How this BornToShare is installed, read only (core-service, from make deploy). Changing it is an operation on
     * the server: .env, then make deploy (or b2s-ctl deploy with the RPM). Never a secret here.
     */
    data: { installation: InstallationInfo | null };
  }

  let { data }: Props = $props();
  let info = $derived(data.installation);

  const MODES: Record<InstallationInfo['mode'], () => string> = {
    containers: () => t('Containers'),
    hybrid: () => t('Hybrid (interface without container)'),
    native: () => t('Without containers')
  };

  let https = $derived(info?.address.scheme === 'https');
  let cert = $derived.by(() => {
    const read = info?.certificate;
    return read && read.ok ? read : null;
  });
  let certError = $derived.by(() => {
    const read = info?.certificate;
    return read && read.ok === false ? read.error : null;
  });
  let publishedBy = $derived.by(() => {
    if (!info) return '';
    if (info.web.published_by === 'proxy') return t('Your reverse proxy, in front of the port of the interface');
    if (info.web.published_by === 'annex') return t('httpd on the annex web server {host}', { host: info.web.annex_host ?? '' });
    return t('httpd on this server');
  });
  // What to write in .env to go to HTTPS (hybrid, native): the certificate and its key on the server that publishes
  let httpsLines = $derived(
    info?.web.published_by === 'proxy'
      ? `FRONTEND_PUBLIC_ORIGIN=https://${info?.address.host ?? 'borntoshare.example.local'}`
      : 'B2S_WEB_CERT=/etc/pki/tls/certs/borntoshare.crt\nB2S_WEB_KEY=/etc/pki/tls/private/borntoshare.key\nB2S_WEB_HTTPS_PORT=443'
  );
</script>

{#if !info}
  <InlineAlert tone="error">{t('Unable to load the installation.')}</InlineAlert>
{:else}
  <div class="inst">
    <section class="panel">
      <header class="panel__head">
        <span class="panel__icon"><i class="bi bi-box-seam" aria-hidden="true"></i></span>
        <div>
          <h3>{t('This installation')}</h3>
          <p>{t('As deployed by make deploy.')}</p>
        </div>
      </header>
      <dl class="facts">
        <dt>{t('Version')}</dt><dd class="mono">{info.version}</dd>
        <dt>{t('Way it runs')}</dt><dd>{MODES[info.mode]()}</dd>
        <dt>{t('Last deployment')}</dt><dd>{info.deployed_at ? formatDateTime(info.deployed_at) : t('Unknown (before this version)')}</dd>
        <dt>{t('Interface published by')}</dt><dd>{publishedBy}</dd>
      </dl>
    </section>

    <section class="panel">
      <header class="panel__head">
        <span class="panel__icon" class:is-ok={https && cert?.state === 'valid'} class:is-warn={!https || (cert && cert.state !== 'valid')}>
          <i class={'bi ' + (https ? 'bi-lock' : 'bi-unlock')} aria-hidden="true"></i>
        </span>
        <div>
          <h3>{t('Public address')}</h3>
          <p>
            {#if info.address.origin}<a class="mono" href={info.address.origin}>{info.address.origin}</a>{:else}{t('Not set')}{/if}
            {#if info.address.scheme}<span class="badge" class:is-http={!https}>{https ? 'HTTPS' : 'HTTP'}</span>{/if}
          </p>
        </div>
      </header>

      {#if https && cert}
        <dl class="facts">
          <dt>{t('Certificate')}</dt><dd class="mono">{cert.subject}</dd>
          <dt>{t('Issued by')}</dt><dd>{cert.self_signed ? t('Itself (self-signed)') : cert.issuer}</dd>
          <dt>{t('Valid until')}</dt><dd>{formatDate(cert.not_after)} · {cert.days_left >= 0 ? t('{count} days left', { count: cert.days_left }) : t('expired')}</dd>
          {#if cert.names.length}<dt>{t('Names')}</dt><dd class="mono">{cert.names.join(', ')}</dd>{/if}
        </dl>
        {#if cert.state === 'expired'}
          <InlineAlert tone="error">{t('The certificate has expired: the browsers refuse the interface. Replace it on the server that publishes, then make deploy.')}</InlineAlert>
        {:else if cert.state === 'expiring'}
          <InlineAlert tone="warning">{t('The certificate expires soon: replace it on the server that publishes, then make deploy.')}</InlineAlert>
        {/if}
        {#if !cert.covers_host}
          <InlineAlert tone="warning">{t('The certificate does not cover {host}: the browsers warn the users.', { host: info.address.host ?? '' })}</InlineAlert>
        {/if}
      {:else if https && certError}
        <InlineAlert tone="info">{t('The certificate could not be read from core-service ({error}). The users still get it from their browser.', { error: t(certError) })}</InlineAlert>
      {:else if !https && info.address.scheme}
        <InlineAlert tone="warning">{t('In HTTP, the passwords cross the network in clear. Go to HTTPS when the certificate is ready.')}</InlineAlert>
        <div class="howto">
          <p>
            {#if info.web.published_by === 'proxy'}
              {t('Publish the interface in HTTPS on your reverse proxy, then in .env on the BornToShare server:')}
            {:else}
              {t('Put the certificate and its key on the server that publishes (and mod_ssl: dnf install mod_ssl), then in .env on the BornToShare server:')}
            {/if}
          </p>
          <pre class="mono">{httpsLines}</pre>
          <p>{t('then make deploy (b2s-ctl deploy with the RPM). The address becomes https://, the cookies are marked Secure.')}</p>
        </div>
      {/if}
    </section>

    <section class="panel">
      <header class="panel__head">
        <span class="panel__icon" class:is-ok={info.setup.completed}><i class="bi bi-flag" aria-hidden="true"></i></span>
        <div>
          <h3>{t('First start')}</h3>
          <p>
            {#if info.setup.completed}
              {info.setup.completed_at ? t('Completed on {date}', { date: formatDate(info.setup.completed_at) }) : t('Completed')}
            {:else}
              {t('Not completed')}
            {/if}
          </p>
        </div>
      </header>
      {#if !info.setup.completed}
        <p><a href="/setup">{t('Go back to the first start')}</a></p>
      {/if}
      {#if info.setup.directory_skipped || info.setup.server_skipped}
        <ul class="left">
          {#if info.setup.directory_skipped}
            <li>{t('Directory left for later: only the local accounts sign in.')} <a href="/admin/identity-sources">{t('Add a directory')}</a></li>
          {/if}
          {#if info.setup.server_skipped}
            <li>{t('File server left for later: no folder is governed yet.')} <a href="/admin/storage-endpoints/new">{t('Add a server')}</a></li>
          {/if}
        </ul>
      {/if}
    </section>

    <section class="panel">
      <header class="panel__head">
        <span class="panel__icon"><i class="bi bi-terminal" aria-hidden="true"></i></span>
        <div>
          <h3>{t('On the server')}</h3>
          <p>{t('In the installation folder (with the RPM: b2s-ctl followed by the same word).')}</p>
        </div>
      </header>
      <dl class="facts ops">
        <dt class="mono">make deploy</dt><dd>{t('Apply a change of .env, or install a new version (b2s-ctl upgrade with the RPM)')}</dd>
        <dt class="mono">make backup</dt><dd>{t('Back up the databases, .env and the secrets')}</dd>
        <dt class="mono">make wizard</dt><dd>{t('The installation wizard again (another database server, the 5S module)')}</dd>
        <dt class="mono">make reset-admin</dt><dd>{t('A new temporary password for the first administrator')}</dd>
      </dl>
    </section>
  </div>
{/if}

<style>
  .inst {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(340px, 1fr));
    gap: 14px;
    align-items: start;
  }

  .panel {
    border: 1px solid var(--b2s-color-border-soft);
    border-radius: var(--b2s-radius-md);
    background: var(--b2s-color-surface);
    padding: 16px 18px;
    display: grid;
    gap: 14px;
    min-width: 0;
  }

  .panel__head {
    display: flex;
    gap: 12px;
    align-items: center;
  }

  .panel__head h3 {
    margin: 0;
    font-size: var(--b2s-fs-md);
  }

  .panel__head p {
    margin: 2px 0 0;
    color: var(--b2s-color-text-muted);
    font-size: var(--b2s-fs-sm);
  }

  .panel__icon {
    width: 36px;
    height: 36px;
    flex: none;
    display: inline-flex;
    align-items: center;
    justify-content: center;
    border-radius: var(--b2s-radius-sm);
    background: var(--b2s-color-primary-soft);
    color: var(--b2s-color-text-strong);
    font-size: 1.1rem;
  }

  .panel__icon.is-ok {
    background: var(--b2s-color-success-soft);
    color: var(--b2s-color-success-strong);
  }

  .panel__icon.is-warn {
    background: var(--b2s-color-warning-soft);
    color: var(--b2s-color-warning-strong);
  }

  .badge {
    margin-left: 8px;
    padding: 1px 8px;
    border-radius: 999px;
    font-size: var(--b2s-fs-xs);
    font-weight: 600;
    background: var(--b2s-color-success-soft);
    color: var(--b2s-color-success-strong);
  }

  .badge.is-http {
    background: var(--b2s-color-warning-soft);
    color: var(--b2s-color-warning-strong);
  }

  .facts {
    display: grid;
    grid-template-columns: max-content minmax(0, 1fr);
    gap: 8px 16px;
    margin: 0;
    font-size: var(--b2s-fs-sm);
  }

  .facts dt {
    color: var(--b2s-color-text-muted);
  }

  .facts dd {
    margin: 0;
    overflow-wrap: anywhere;
  }

  .ops dt {
    color: var(--b2s-color-text-strong);
  }

  .mono {
    font-family: var(--b2s-font-mono);
  }

  .howto {
    display: grid;
    gap: 8px;
    font-size: var(--b2s-fs-sm);
  }

  .howto p {
    margin: 0;
  }

  .howto pre {
    margin: 0;
    padding: 10px 12px;
    border-radius: var(--b2s-radius-sm);
    background: var(--b2s-color-surface-muted);
    white-space: pre-wrap;
    font-size: var(--b2s-fs-xs);
  }

  .left {
    margin: 0;
    padding-left: 18px;
    display: grid;
    gap: 6px;
    font-size: var(--b2s-fs-sm);
  }
</style>
