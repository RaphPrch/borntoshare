<script lang="ts">

  import { goto } from '$app/navigation';
  import { t } from '#lib/i18n/index.ts';
  import { createZone, updateZone, putZoneProvisioningPolicy } from '#lib/api/zones.ts';
  import { createIdentitySource, updateIdentitySource, runIdentitySnapshot } from '#lib/api/identity-sources.ts';
  import { createStorageEndpoint, updateStorageEndpoint, recordStorageEndpointProbeResult } from '#lib/api/storage-endpoints.ts';
  import { createIdentity } from '#lib/api/identity.ts';
  import { createStorageRoot, updateStorageRootOwners } from '#lib/api/storage-roots.ts';
  import { searchIdentityDirectory } from '#lib/api/identity-browser.ts';
  import { resolveCredentials } from '#lib/api/credentials.ts';
  import { chooseSetupModules, completeSetup, skipSetupStep } from '#lib/api/admin-advanced-settings.ts';
  import { apiPostData } from '#lib/api/client.ts';
  import { formatDate } from '#lib/utils/format.ts';
  import { runProbeWithPolling, buildIdentitySourceProbeRequest, syncStorageRootDiscoveryForEndpoint } from '#lib/jobs/probe-runner.ts';
  import { buildStorageEndpointConnectProbeRequest } from '#lib/jobs/probe-builders.ts';
  import { extractDomainFromUsername } from '#lib/jobs/storage-endpoint-probe.ts';
  import TlsCertificateField from '#lib/components/identity-sources/TlsCertificateField.svelte';

  interface Props {
    data: { status: Record<string, any> };
  }

  let { data }: Props = $props();

  type StepKey = 'modules' | 'zone' | 'directory' | 'server' | 'identities' | 'roles' | 'folders' | 'done';
  type Group = { key: string; title: string; item: Record<string, any>; role: 'platform_admin' | 'user' };
  type Check = { label: string; ok: boolean | null; value: string };

  // The same steps for every installation; what each one asks follows the modules chosen at the first one
  const STEPS: { key: StepKey; label: () => string; hint: () => string }[] = [
    { key: 'modules', label: () => t('Modules'), hint: () => t('Governance, 5S or both') },
    { key: 'zone', label: () => t('Zone'), hint: () => t('Where your servers are') },
    { key: 'directory', label: () => t('Directory'), hint: () => t('Who your users are') },
    { key: 'server', label: () => t('File server'), hint: () => t('Where the folders are') },
    { key: 'identities', label: () => t('Identities'), hint: () => t('Who can sign in') },
    { key: 'roles', label: () => t('Roles'), hint: () => t('Who administers') },
    { key: 'folders', label: () => t('Folders'), hint: () => (modules.governance ? t('Which folders to govern') : t('Which shares to measure')) },
    { key: 'done', label: () => t('Ready'), hint: () => t('Your first folders') }
  ];

  // svelte-ignore state_referenced_locally (an initial value, read once as before)
  const status = data.status ?? {};
  const baseToDomain = (dn: string) =>
    dn.split(',').map((part) => part.trim()).filter((part) => /^dc=/i.test(part)).map((part) => part.slice(3)).join('.');

  // Modules: chosen once (the first step), then switched in Advanced settings › Features. The 5S needs a license.
  const chosen: string[] | null = Array.isArray(status.modules) ? status.modules : null;
  let modules = $state({
    governance: chosen ? chosen.includes('governance') : true,
    fives: chosen ? chosen.includes('fives') : Boolean(status.features?.fives?.switched_on && status.features?.fives?.licensed)
  });
  let fivesLicense = $state<{ licensed: boolean; expires_on: string | null }>({ licensed: Boolean(status.features?.fives?.licensed), expires_on: null });
  let licenseKey = $state('');
  let licenseBusy = $state(false);
  let licenseError = $state('');
  let gov = $derived(modules.governance);

  let zoneId: number | null = status.zone?.id ?? null;
  let zone = $state({ name: status.zone?.name ?? '', description: status.zone?.description ?? '' });

  let sourceId: number | null = status.directory?.id ?? null;
  let directory = $state({
    name: status.directory?.name ?? '',
    flavor: (status.directory?.directory_flavor ?? 'ad') as 'ad' | 'openldap',
    protocol: (status.directory?.protocol ?? 'ldaps') as 'ldap' | 'ldaps',
    host: status.directory?.host ?? '',
    port: Number(status.directory?.port ?? 636),
    base: status.directory?.base_dn ?? '',
    account: status.directory?.bind_dn ?? '',
    password: '',
    ref: (status.directory?.bind_password_ref ?? null) as string | null,
    verify: status.directory ? Boolean(status.directory.tls_verify) : true,
    ca: status.directory?.tls_ca_pem ?? '',
    tlsName: status.directory?.tls_server_name ?? '',
    ou: status.group_ou ?? ''
  });
  let directoryTested = $state(Boolean(sourceId));
  let directoryChecks = $state<Check[]>([]);

  let serverId: number | null = status.server?.id ?? null;
  let server = $state({
    name: status.server?.name ?? '',
    host: status.server?.host ?? '',
    account: status.server?.bind_dn ?? '',
    password: '',
    ref: (status.server?.bind_password_ref ?? null) as string | null
  });
  let serverTested = $state(Boolean(serverId));
  // The last test of each, made before the object exists: recorded on it once created (state, shares found)
  let serverProbe: any = null;
  let directoryProbeRequest: Parameters<typeof buildIdentitySourceProbeRequest>[0] | null = null;
  let serverChecks = $state<Check[]>([]);

  let groups = $state<Group[]>([]);
  let picked = $state<Record<string, Group>>({});
  let query = $state('');
  let groupsLoading = $state(false);
  let groupsError = $state('');
  let snapshotStarted = false;

  let shares = $state<string[]>([]);
  let sharesLoading = $state(false);
  let sharesError = $state('');
  let pickedShares = $state<Record<string, boolean>>({});
  let peopleQuery = $state('');
  let people = $state<Group[]>([]);
  let peopleLoading = $state(false);
  let guardians = $state<Record<string, Group>>({});
  let foldersCreated = $state(0);
  let importedGroups = $state(Number(status.imported_groups ?? 0));

  // Resume at the first step left to do
  // Started without directory: the local accounts only; identities and roles (groups of the directory) are skipped
  let directorySkipped = $state(Boolean(status.directory_skipped));
  // Started without file server: added later in Servers, its folders too
  let serverSkipped = $state(Boolean(status.server_skipped));
  const SKIPPED_WITHOUT_DIRECTORY: StepKey[] = ['identities', 'roles'];
  const skipped = (index: number) =>
    (directorySkipped && SKIPPED_WITHOUT_DIRECTORY.includes(STEPS[index]?.key)) || (serverSkipped && STEPS[index]?.key === 'folders');
  const resumeAt = !chosen ? 0 : !zoneId ? 1 : !sourceId && !status.directory_skipped ? 2 : !serverId && !status.server_skipped ? 3
    : status.directory_skipped || status.imported_groups > 0 ? 6 : 4;  // 6: folders
  let firstStep = resumeAt;
  // svelte-ignore state_referenced_locally (an initial value, read once as before)
  while (skipped(firstStep)) firstStep += 1;
  let at = $state(firstStep);
  let top = $state(firstStep);
  let busy = $state(false);
  let testing = $state(false);
  let errorMessage = $state('');

  let current = $derived(STEPS[at].key);
  let pickedGroups = $derived(Object.values(picked));
  let admins = $derived(pickedGroups.filter((group) => group.role === 'platform_admin').length);
  let isLdaps = $derived(directory.protocol === 'ldaps');
  let pickedShareList = $derived(shares.filter((share) => pickedShares[share]));
  let guardianList = $derived(Object.values(guardians));
  let directoryReady =
    $derived(!!directory.name.trim() && !!directory.host.trim() && !!directory.base.trim() && !!directory.account.trim() &&
    (!!directory.password || !!directory.ref) && (!gov || !!directory.ou.trim()));
  let serverReady = $derived(!!server.name.trim() && !!server.host.trim() && !!server.account.trim() && (!!server.password || !!server.ref));
  let canContinue =
    $derived(current === 'modules' ? (modules.governance || modules.fives) && (!modules.fives || fivesLicense.licensed)
    : current === 'zone' ? !!zone.name.trim()
    : current === 'directory' ? directoryReady && directoryTested
    : current === 'server' ? serverReady && serverTested
    // The governance gives its accesses to the groups imported here; the 5S alone can start with the local account
    : current === 'identities' ? !gov || pickedGroups.length > 0 || status.imported_groups > 0
    : current === 'folders' ? pickedShareList.length > 0
    : true);
  let moduleNames = $derived([modules.governance ? t('Governance') : '', modules.fives ? '5S' : ''].filter(Boolean).join(' + '));

  let placed = $derived([
    { label: t('Modules'), value: top > 0 ? moduleNames : '', step: 0 },
    { label: t('Zone'), value: top > 1 ? zone.name : '', step: 1 },
    { label: t('Directory'), value: directorySkipped ? t('None: local accounts') : top > 2 ? `${directory.name} · ${directory.protocol.toUpperCase()}` : '', step: 2 },
    { label: t('File server'), value: serverSkipped ? t('Later, in Servers') : top > 3 ? `${server.name} · ${server.host}` : '', step: 3 },
    { label: t('Identities'), value: directorySkipped ? t('Skipped') : top > 4 ? t('{count} group(s)', { count: importedGroups || pickedGroups.length }) : '', step: 4 },
    { label: t('Roles'), value: directorySkipped ? t('Skipped') : top > 5 ? t('Done') : '', step: 5 },
    { label: t('Folders'), value: serverSkipped ? t('Skipped') : top > 6 ? t('{count} folder(s)', { count: foldersCreated }) : '', step: 6 }
  ]);

  /** The 5S is licensed: the key is checked here, offline, as in Advanced settings › Features */
  async function activateLicense() {
    if (licenseBusy) return;
    licenseBusy = true;
    licenseError = '';
    try {
      const next: any = await apiPostData(fetch, '/admin/advanced-settings/license', { key: licenseKey.trim() });
      const item = (next?.features ?? []).find((feature: any) => feature.key === 'fives');
      if (item?.licensed) {
        fivesLicense = { licensed: true, expires_on: item.expires_on ?? null };
        modules.fives = true;
        licenseKey = '';
      } else {
        licenseError = t('This key does not open the 5S.');
      }
    } catch (error) {
      licenseError = message(error, t('This license key is refused.'));
    } finally {
      licenseBusy = false;
    }
  }

  function touchDirectory() {
    directoryTested = false;
    directoryChecks = [];
  }

  function touchServer() {
    serverTested = false;
    serverChecks = [];
  }

  function setFlavor(flavor: 'ad' | 'openldap') {
    directory.flavor = flavor;
    touchDirectory();
  }

  function setProtocol(protocol: 'ldap' | 'ldaps') {
    directory.protocol = protocol;
    if (protocol === 'ldaps' && Number(directory.port) === 389) directory.port = 636;
    if (protocol === 'ldap' && Number(directory.port) === 636) directory.port = 389;
    touchDirectory();
  }

  const message = (error: unknown, fallback: string) => (error instanceof Error && error.message ? error.message : fallback);

  async function storedRef(secretName: string, username: string, password: string, ref: string | null): Promise<string | null> {
    if (!password) return ref;
    const resolved = await resolveCredentials(fetch, { username, password, secret_ref: ref }, { secretName, mode: 'edit' });
    return resolved.secret_ref ?? ref;
  }

  const detailChecks = (details: Record<string, any>): Check[] =>
    [
      isLdaps ? { label: t('Server certificate'), ok: details.tls_ok ?? null, value: details.tls_ok === false ? t('Refused') : details.tls_verified ? t('Verified') : t('Not verified') } : null,
      { label: t('Service account sign-in'), ok: details.bind_ok ?? null, value: details.bind_ok ? t('Succeeded') : t('Failed') },
      { label: t('Reading the base DN'), ok: details.base_dn_ok ?? null, value: details.base_dn_ok ? t('Allowed') : t('Refused') }
    ].filter((check): check is Check => check !== null && check.ok !== null);

  async function testDirectory() {
    testing = true;
    errorMessage = '';
    directoryChecks = [];
    try {
      const protocol = directory.protocol;
      directory.ref = await storedRef(`identity-source/${directory.host.trim()}`, directory.account.trim(), directory.password, directory.ref);
      directory.password = '';
      directoryProbeRequest = {
        protocol,
        host: directory.host.trim(),
        port: Number(directory.port),
        baseDn: directory.base.trim(),
        bindDn: directory.account.trim(),
        secretRef: directory.ref,
        authMode: 'simple',
        tlsVerify: directory.verify,
        tlsCaPem: directory.ca,
        tlsServerName: directory.tlsName,
        identitySourceId: sourceId,
        uiOrigin: 'wizard'
      };
      const result: any = await runProbeWithPolling({
        fetchFn: fetch,
        request: buildIdentitySourceProbeRequest(directoryProbeRequest),
        intervalMs: 1200,
        maxAttempts: 30
      });
      directoryTested = Boolean(result.ok);
      const details = result.result?.details ?? {};
      directoryChecks = detailChecks(details);
      if (!result.ok) errorMessage = t(String(result.result?.details?.hint ?? result.errorMessage ?? 'The connection test failed.'));
    } catch (error) {
      directoryTested = false;
      errorMessage = message(error, t('The connection test failed.'));
    } finally {
      testing = false;
    }
  }

  async function testServer() {
    testing = true;
    errorMessage = '';
    serverChecks = [];
    try {
      const username = server.account.trim();
      server.ref = await storedRef(`storage-endpoint/smb/${server.host.trim()}`, username, server.password, server.ref);
      server.password = '';
      const result: any = await runProbeWithPolling({
        fetchFn: fetch,
        request: buildStorageEndpointConnectProbeRequest({
          protocol: 'smb',
          host: server.host.trim(),
          port: 445,
          username,
          domain: extractDomainFromUsername(username),
          secretRef: server.ref,
          password: null,
          discover: true,
          timeoutSec: 20,
          uiOrigin: 'wizard'
        }),
        intervalMs: 1200,
        maxAttempts: 30
      });
      serverTested = Boolean(result.ok);
      serverProbe = result.ok ? result : null;
      const details = result.result?.details ?? {};
      if (result.ok) {
        const shares = Array.isArray(details.roots) ? details.roots.length : null;
        serverChecks = [
          { label: t('Connection to the server'), ok: true, value: t('Succeeded') },
          ...(shares !== null ? [{ label: t('Shares found'), ok: true, value: String(shares) }] : []),
          { label: t('Reading the rights'), ok: details.acl_capability !== false, value: details.acl_capability === false ? t('Refused') : t('Allowed') }
        ];
      } else {
        errorMessage = t(String(result.result?.message ?? result.errorMessage ?? 'The connection test failed.'));
      }
    } catch (error) {
      serverTested = false;
      errorMessage = message(error, t('The connection test failed.'));
    } finally {
      testing = false;
    }
  }

  async function loadGroups() {
    if (!sourceId) return;
    groupsLoading = true;
    groupsError = '';
    try {
      const found: any = await searchIdentityDirectory(fetch, {
        sourceId,
        q: query.trim(),
        scope: 'subtree',
        principalType: 'group',
        enabledOnly: false,
        limit: 100
      });
      groups = (found.items ?? []).map((item: any) => {
        const key = String(item.dn ?? item.external_id ?? item.username);
        return { key, item, title: String(item.display_name ?? item.username ?? item.dn), role: picked[key]?.role ?? 'user' };
      });
    } catch (error) {
      groups = [];
      groupsError = message(error, t('Unable to read the groups of the directory.'));
    } finally {
      groupsLoading = false;
    }
  }

  async function loadShares() {
    sharesLoading = true;
    sharesError = '';
    try {
      const username = server.account.trim();
      const result: any = await runProbeWithPolling({
        fetchFn: fetch,
        request: buildStorageEndpointConnectProbeRequest({
          protocol: 'smb',
          host: server.host.trim(),
          port: 445,
          username,
          domain: extractDomainFromUsername(username),
          secretRef: server.ref,
          password: null,
          discover: true,
          timeoutSec: 20,
          uiOrigin: 'wizard'
        }),
        intervalMs: 1200,
        maxAttempts: 30
      });
      shares = Array.isArray(result.result?.details?.roots) ? result.result.details.roots.map(String) : [];
      if (!result.ok) sharesError = t('Unable to read the shares of the server.');
    } catch (error) {
      sharesError = message(error, t('Unable to read the shares of the server.'));
    } finally {
      sharesLoading = false;
    }
  }

  async function loadPeople() {
    if (!sourceId) return;
    peopleLoading = true;
    try {
      const found: any = await searchIdentityDirectory(fetch, {
        sourceId,
        q: peopleQuery.trim(),
        scope: 'subtree',
        principalType: 'user',
        enabledOnly: false,
        limit: 50
      });
      people = (found.items ?? []).map((item: any) => ({
        key: String(item.dn ?? item.external_id ?? item.username),
        item,
        title: String(item.display_name ?? item.username ?? item.dn),
        role: 'user' as const
      }));
    } catch {
      people = [];
    } finally {
      peopleLoading = false;
    }
  }

  function toggleGuardian(person: Group, checked: boolean) {
    const next = { ...guardians };
    if (checked) next[person.key] = person;
    else delete next[person.key];
    guardians = next;
  }

  function enterStep() {
    if (STEPS[at].key === 'identities') void loadGroups();
    if (STEPS[at].key === 'folders') {
      if (!shares.length) void loadShares();
      if (gov && !people.length) void loadPeople();
    }
  }

  async function skipFolders() {
    if (busy) return;
    busy = true;
    errorMessage = '';
    try {
      await completeSetup(fetch);
      at += 1;
      top = Math.max(top, at);
    } catch (error) {
      errorMessage = message(error, t('Unable to save this step.'));
    } finally {
      busy = false;
    }
  }

  function togglePick(group: Group, checked: boolean) {
    const next = { ...picked };
    if (checked) next[group.key] = group;
    else delete next[group.key];
    picked = next;
  }

  async function saveStep() {
    if (current === 'modules') {
      await chooseSetupModules(fetch, { governance: modules.governance, fives: modules.fives });
    }
    if (current === 'zone') {
      const code = zone.name.normalize('NFD').replace(/[^A-Za-z0-9]/g, '').toUpperCase().slice(0, 16) || 'ZONE';
      const payload = { name: zone.name.trim(), code, description: zone.description.trim() || null };
      if (zoneId) await updateZone(fetch, zoneId, payload);
      else zoneId = Number((await createZone(fetch, payload) as any)?.id);
    }
    if (current === 'directory') {
      directorySkipped = false;
      const payload: any = {
        type: 'ad',
        name: directory.name.trim(),
        directory_flavor: directory.flavor,
        protocol: directory.protocol,
        host: directory.host.trim(),
        port: Number(directory.port),
        base_dn: directory.base.trim(),
        domain_name: baseToDomain(directory.base) || null,
        bind_dn: directory.account.trim(),
        bind_password_ref: directory.ref,
        tls_verify: directory.verify,
        tls_ca_pem: directory.ca.trim() || null,
        tls_server_name: directory.tlsName.trim() || null,
        // Without the governance, BornToShare creates nothing in the directory: it reads it (sign-in, Kerberos of the scanner)
        capabilities: { auth: true, import_groups: true, snapshot_enabled: true, provisioning: gov },
        auth_enabled: true,
        is_active: true
      };
      const created = !sourceId;
      if (sourceId) await updateIdentitySource(fetch, sourceId, payload);
      else sourceId = Number((await createIdentitySource(fetch, payload) as any)?.id);
      // The test passed before the directory existed: again, attached to it, so that its state is recorded
      if (created && directoryTested && directoryProbeRequest) {
        void runProbeWithPolling({
          fetchFn: fetch,
          request: buildIdentitySourceProbeRequest({ ...directoryProbeRequest, identitySourceId: sourceId }),
          intervalMs: 1500,
          maxAttempts: 30
        }).catch(() => null);
      }
      if (gov) {
        await putZoneProvisioningPolicy(fetch, Number(zoneId), {
          enabled: true,
          ou_strategy: 'zone_static',
          static_ou_dn: directory.ou.trim(),
          base_ou_dn: directory.ou.trim()
        } as any);
      }
      if (!snapshotStarted) {
        snapshotStarted = true;
        await runIdentitySnapshot(fetch, sourceId, 'full').catch(() => null);
      }
    }
    if (current === 'server') {
      serverSkipped = false;
      const payload: any = {
        name: server.name.trim(),
        endpoint_type: 'smb',
        protocol: 'smb',
        host: server.host.trim(),
        port: 445,
        auth_type: 'ntlm',
        bind_dn: server.account.trim(),
        bind_password_ref: server.ref,
        identity_source_id: sourceId,
        zone_id: zoneId,
        is_active: true,
        status: 'active'
      };
      if (serverId) await updateStorageEndpoint(fetch, serverId, payload);
      else serverId = Number((await createStorageEndpoint(fetch, payload))?.id);
      // The test passed before the server existed: its state and the shares it found, recorded on the server
      if (serverId && serverProbe) {
        const probe = serverProbe;
        serverProbe = null;
        await recordStorageEndpointProbeResult(fetch, serverId, {
          last_probe_status: 'success',
          last_probe_at: new Date().toISOString(),
          last_probe_message: null,
          source_type: 'storage_endpoint_ui_probe'
        } as any).catch(() => null);
        await syncStorageRootDiscoveryForEndpoint(fetch, serverId, probe.result ?? probe).catch(() => null);
      }
    }
    if (current === 'roles') {
      for (const group of pickedGroups) {
        await createIdentity(fetch, {
          identity_type: 'group',
          auth_source: 'ad',
          identity_source_id: sourceId,
          application_role: group.role,
          principal: {
            type: 'group',
            external_id: group.item.external_id ?? group.item.dn ?? group.item.username,
            dn: group.item.dn ?? null,
            username: group.item.username ?? null,
            upn: null,
            display_name: group.title,
            email: null
          }
        } as any);
      }
      importedGroups += pickedGroups.length;
      picked = {};
    }
    if (current === 'folders') {
      const guardianIds: number[] = [];
      for (const person of guardianList) {
        const created: any = await createIdentity(fetch, {
          identity_type: 'user',
          auth_source: 'ad',
          identity_source_id: sourceId,
          application_role: 'user',
          principal: {
            type: 'user',
            external_id: person.item.external_id ?? person.item.dn ?? person.item.username,
            dn: person.item.dn ?? null,
            username: person.item.username ?? null,
            upn: person.item.upn ?? null,
            display_name: person.title,
            email: person.item.email ?? null
          }
        } as any);
        guardianIds.push(Number(created?.id));
      }
      for (const share of pickedShareList) {
        const name = share.split('\\').filter(Boolean).pop() ?? share;
        const root = await createStorageRoot(fetch, { storage_endpoint_id: Number(serverId), name, root_path: share } as any);
        await updateStorageRootOwners(fetch, Number(root.id), { guardian_ids: guardianIds });
        foldersCreated += 1;
      }
      await completeSetup(fetch);
    }
  }

  /** To a step, over those skipped; reaching the end without folders to create: the setup is over there */
  async function moveTo(index: number) {
    while (skipped(index)) index += 1;
    if (STEPS[index]?.key === 'done') await completeSetup(fetch);
    at = index;
    top = Math.max(top, at);
    enterStep();
  }

  async function next() {
    if (!canContinue || busy) return;
    busy = true;
    errorMessage = '';
    try {
      await saveStep();
      await moveTo(at + 1);
    } catch (error) {
      errorMessage = message(error, t('Unable to save this step.'));
    } finally {
      busy = false;
    }
  }

  /** A step left for later, done from the console: the directory (local accounts only) or the file server */
  async function skipStep(step: 'directory' | 'server') {
    if (busy) return;
    busy = true;
    errorMessage = '';
    try {
      await skipSetupStep(fetch, step);
      if (step === 'directory') directorySkipped = true;
      else serverSkipped = true;
      await moveTo(at + 1);
    } catch (error) {
      errorMessage = message(error, t('Unable to save this step.'));
    } finally {
      busy = false;
    }
  }

  function goToStep(index: number) {
    while (index > 0 && skipped(index)) index -= 1;
    if (index > top) return;
    errorMessage = '';
    at = index;
    enterStep();
  }

  async function finish(path: string) {
    busy = true;
    await goto(path, { refreshAll: true });
  }

  enterStep();
  // Resumed at the end (the steps left were skipped): the setup is over
  if (STEPS[firstStep].key === 'done') void completeSetup(fetch).catch(() => null);
</script>

<svelte:head><title>{t('First start')} · BornToShare</title></svelte:head>

<div class="sp">
  <aside class="sp-path" aria-label={t('Setup steps')}>
    <div class="sp-brand"><b aria-hidden="true">B</b><strong>BornToShare</strong></div>
    <h1>{t('Let\'s set everything up.')} <mark>{t('Eight steps.')}</mark></h1>
    <p>{t('The application is empty. Each step is saved: you can leave and come back here.')}</p>
    <ol class="sp-steps">
      {#each STEPS as step, index}
        {@const off = skipped(index) || (index !== at && ((step.key === 'directory' && directorySkipped) || (step.key === 'server' && serverSkipped)))}
        {@const state = index === at ? 'cur' : off ? 'skip' : index < top ? 'done' : ''}
        <li class={state}>
          <button type="button" class={`sp-step ${state}`} disabled={index > top || skipped(index)} aria-current={index === at ? 'step' : undefined} onclick={() => goToStep(index)}>
            <span class="sp-pip" aria-hidden="true">{state === 'done' ? '✓' : state === 'skip' ? '–' : index + 1}</span>
            <span><strong>{step.label()}</strong><small>{off ? (step.key === 'directory' ? t('Local accounts for now') : step.key === 'server' ? t('Later, in Servers') : step.key === 'folders' ? t('Skipped: no server') : t('Skipped: no directory')) : step.hint()}</small></span>
          </button>
        </li>
      {/each}
    </ol>
  </aside>

  <main class="sp-stage">
    <section class="sp-panel">
      <div class="sp-form">
        <div>
          <span class="sp-count">{t('Step {at} of {total}', { at: at + 1, total: STEPS.length })}</span>
          {#if current === 'modules'}
            <h2>{t('What is BornToShare for here?')}</h2>
            <p class="sp-lead">{t('Choose the access governance, the 5S, or both. The next steps only ask what the chosen modules need; the other one can be added later in Advanced settings › Features.')}</p>
          {:else if current === 'zone'}
            <h2>{t('Start by creating a zone')}</h2>
            <p class="sp-lead">{t('A zone groups the servers of a place or an entity. You can add others later.')}</p>
          {:else if current === 'directory'}
            <h2>{t('Connect your directory')}</h2>
            <p class="sp-lead">{gov ? t('Your colleagues sign in with it, and BornToShare creates in it the groups that give the accesses.') : t('Your colleagues sign in with it, and the 5S scanner signs in to the servers through it (Kerberos). BornToShare only reads it.')}</p>
          {:else if current === 'server'}
            <h2>{t('Add a file server')}</h2>
            <p class="sp-lead">{gov ? t('The server that holds the folders to govern in the zone {zone}.', { zone: zone.name }) : t('The server that holds the shares to measure in the zone {zone}.', { zone: zone.name })}</p>
            <p class="sp-note">{t('No file server yet? « Skip: later » goes on without it: add it in Servers, then its folders.')}</p>
        {:else if current === 'identities'}
            <h2>{t('Choose who can sign in')}</h2>
            <p class="sp-lead">{gov ? t('Import the groups of the directory whose members will use BornToShare.') : t('Import the groups whose members will see the 5S. Optional: the local administrator account is enough to start.')}</p>
          {:else if current === 'roles'}
            <h2>{t('Give each group a role')}</h2>
            <p class="sp-lead">{t('The role decides what can be done in BornToShare, not what can be opened on the file server.')}</p>
          {:else if current === 'folders'}
            <h2>{gov ? t('Choose your first folders') : t('Choose the shares to measure')}</h2>
            <p class="sp-lead">{gov ? t('Tick the shares to govern, then name their guardians. You can add others later.') : t('The 5S scanner measures them at its next window: size, age, duplicates, clutter. You can add others later.')}</p>
          {:else}
            <h2>{t('BornToShare is ready')}</h2>
            <p class="sp-lead">{serverSkipped ? t('No file server yet: add it in Servers, then its folders.') : !foldersCreated ? t('No folder yet: add them from the Folders menu.') : gov ? t('Your folders are in place: what is left is to ask for accesses.') : t('Your shares are in place: their first 5S measure starts at the next window of the scanner.')}</p>
          {/if}
        </div>

        {#if current === 'modules'}
          <div class="sp-mods">
            <label class="sp-mod" class:on={modules.governance}>
              <input type="checkbox" bind:checked={modules.governance} />
              <i class="bi bi-shield-check" aria-hidden="true"></i>
              <span>
                <strong>{t('Access governance')}</strong>
                <small>{t('Access requests and their decisions by the guardians, groups created in the directory, exposure of the folders.')}</small>
                <em class="sp-tag">{t('Included')}</em>
              </span>
            </label>
            <label class="sp-mod" class:on={modules.fives}>
              <input type="checkbox" bind:checked={modules.fives} />
              <i class="bi bi-stars" aria-hidden="true"></i>
              <span>
                <strong>{t('5S and data hygiene')}</strong>
                <small>{t('5S score of the shares, duplicates, age of the data, clutter, growth, a scanner on the servers without agent, and the 5S report.')}</small>
                {#if fivesLicense.licensed}
                  <em class="sp-tag ok">{t('Licensed')}{fivesLicense.expires_on ? ` · ${t('until {date}', { date: formatDate(fivesLicense.expires_on) })}` : ''}</em>
                {:else}
                  <em class="sp-tag">{t('License required')}</em>
                {/if}
              </span>
            </label>
          </div>
          {#if modules.fives && !fivesLicense.licensed}
            <form class="sp-key" onsubmit={(event) => { event.preventDefault(); void activateLicense(); }}>
              <label class="sp-f wide" for="sp-license">{t('License key of the 5S')}
                <textarea id="sp-license" rows="3" bind:value={licenseKey} spellcheck="false" autocomplete="off" placeholder="B2S-AAAAA-BBBBB-…"></textarea>
                <small>{t('Checked here, without any connection: nothing leaves BornToShare.')}</small>
              </label>
              <button type="submit" class="sp-btn" disabled={licenseBusy || licenseKey.trim().length < 20}>
                {#if licenseBusy}<span class="spinner-border spinner-border-sm" aria-hidden="true"></span>{/if}
                {t('Activate')}
              </button>
            </form>
            {#if licenseError}<p class="sp-note bad" role="alert">{licenseError}</p>{/if}
          {/if}
          {#if !modules.governance && !modules.fives}
            <p class="sp-note warn">{t('Choose at least one module.')}</p>
          {:else if !modules.governance}
            <p class="sp-note">{t('5S only: BornToShare reads the directory and the servers and creates nothing in them. Access requests and exposure stay hidden; the guardians of a folder see its 5S.')}</p>
          {/if}
        {:else if current === 'zone'}
          <div class="sp-grid">
            <label class="sp-f" for="sp-zone-name">{t('Zone name')}<input id="sp-zone-name" bind:value={zone.name} autocomplete="off" /></label>
            <label class="sp-f" for="sp-zone-desc">{t('Description')}<input id="sp-zone-desc" bind:value={zone.description} autocomplete="off" /><small>{t('Optional')}</small></label>
          </div>
        {:else if current === 'directory'}
          <div class="sp-row">
            <div class="sp-seg" role="group" aria-label={t('Directory type')}>
              <button type="button" class:on={directory.flavor === 'ad'} onclick={() => setFlavor('ad')}>Active Directory</button>
              <button type="button" class:on={directory.flavor === 'openldap'} onclick={() => setFlavor('openldap')}>OpenLDAP</button>
            </div>
            <div class="sp-seg" role="group" aria-label={t('Connection')}>
              <button type="button" class:on={isLdaps} onclick={() => setProtocol('ldaps')}>LDAPS</button>
              <button type="button" class:on={!isLdaps} onclick={() => setProtocol('ldap')}>LDAP</button>
            </div>
          </div>
          {#if !isLdaps}
            <p class="sp-note warn">{t('LDAP · port 389. The password of the service account travels unencrypted.')}</p>
          {/if}
          <div class="sp-grid" oninput={touchDirectory}>
            <label class="sp-f" for="sp-dir-name">{t('Name')}<input id="sp-dir-name" bind:value={directory.name} autocomplete="off" /></label>
            <label class="sp-f" for="sp-dir-host">{t('Hostname / IP')}<input id="sp-dir-host" class="mono" bind:value={directory.host} autocomplete="off" /></label>
            <label class="sp-f" for="sp-dir-port">{t('Port')}<input id="sp-dir-port" type="number" min="1" max="65535" bind:value={directory.port} /></label>
            <label class="sp-f" for="sp-dir-base">{t('Base DN')}<input id="sp-dir-base" class="mono" bind:value={directory.base} placeholder="DC=example,DC=test" autocomplete="off" /></label>
            <label class="sp-f" for="sp-dir-account">{t('Service account')}<input id="sp-dir-account" class="mono" bind:value={directory.account} autocomplete="off" placeholder={directory.flavor === 'ad' ? 'svc-b2s@example.test' : 'cn=b2s,ou=services,dc=example,dc=test'} /></label>
            <label class="sp-f" for="sp-dir-password">{t('Password')}<input id="sp-dir-password" type="password" bind:value={directory.password} autocomplete="new-password" placeholder={directory.ref ? t('Already saved') : ''} /><small>{t('Stored encrypted, never shown again.')}</small></label>
            {#if gov}
              <label class="sp-f wide" for="sp-dir-ou">{t('Where to create the groups of this zone')}<input id="sp-dir-ou" class="mono" bind:value={directory.ou} placeholder="OU=B2S Groups,DC=example,DC=test" autocomplete="off" /></label>
            {/if}
            {#if isLdaps}
              <label class="sp-switch wide" for="sp-dir-verify"><input id="sp-dir-verify" type="checkbox" bind:checked={directory.verify} onchange={touchDirectory} /> {t('Check the server certificate')}</label>
              {#if directory.verify}
                <div class="sp-f wide">
                  <label for="sp-dir-ca">{t('Certificate authority (PEM)')}</label>
                  <TlsCertificateField id="sp-dir-ca" bind:pem={directory.ca} bind:serverName={directory.tlsName} host={directory.host} port={directory.port} onChange={touchDirectory} />
                </div>
                <label class="sp-f" for="sp-dir-tls">{t('Name in the certificate')}<input id="sp-dir-tls" class="mono" bind:value={directory.tlsName} placeholder="dc01.example.test" autocomplete="off" /><small>{t('Only if the host is an IP address.')}</small></label>
              {:else}
                <p class="sp-note warn wide">{t('The connection is encrypted, but the identity of the server is not verified.')}</p>
              {/if}
            {/if}
          </div>
          <div class="sp-test">
            <button type="button" class="sp-btn" disabled={!directoryReady || testing} onclick={testDirectory}>
              {#if testing}<span class="spinner-border spinner-border-sm" aria-hidden="true"></span>{/if}
              {testing ? t('Testing…') : t('Test the directory')}
            </button>
            {#if directoryChecks.length}
              <div class="sp-checks">
                {#each directoryChecks as check}<div><span>{check.label}</span><i class={check.ok ? 'ok' : 'bad'}>{check.value}</i></div>{/each}
              </div>
            {/if}
          </div>
          <p class="sp-note">{t('No directory yet? « Skip: local accounts » starts with the local accounts only; the directory is added later in Directories. For Windows servers, declare then the DNS of their domain in Advanced settings › Network: the domain controller is found through it.')}</p>
        {:else if current === 'server'}
          <div class="sp-grid" oninput={touchServer}>
            <label class="sp-f" for="sp-srv-name">{t('Name')}<input id="sp-srv-name" bind:value={server.name} autocomplete="off" /></label>
            <label class="sp-f" for="sp-srv-host">{t('Hostname / IP')}<input id="sp-srv-host" class="mono" bind:value={server.host} autocomplete="off" /></label>
            <label class="sp-f" for="sp-srv-account">{t('Service account')}<input id="sp-srv-account" class="mono" bind:value={server.account} autocomplete="off" placeholder="EXAMPLE\svc-b2s-files" /><small>{gov ? t('Full control on the shares to govern. Local administrator only to create shares from BornToShare.') : t('Read access to the shares to measure. Local administrator to run the 5S scanner on the server (WinRM); without it, the shares are measured through the network.')}</small></label>
            <label class="sp-f" for="sp-srv-password">{t('Password')}<input id="sp-srv-password" type="password" bind:value={server.password} autocomplete="new-password" placeholder={server.ref ? t('Already saved') : ''} /><small>{t('Stored encrypted, never shown again.')}</small></label>
          </div>
          <div class="sp-test">
            <button type="button" class="sp-btn" disabled={!serverReady || testing} onclick={testServer}>
              {#if testing}<span class="spinner-border spinner-border-sm" aria-hidden="true"></span>{/if}
              {testing ? t('Testing…') : t('Test the connection')}
            </button>
            {#if serverChecks.length}
              <div class="sp-checks">
                {#each serverChecks as check}<div><span>{check.label}</span><i class={check.ok ? 'ok' : 'bad'}>{check.value}</i></div>{/each}
              </div>
            {/if}
          </div>
        {:else if current === 'identities'}
          <form class="sp-search" onsubmit={(event) => { event.preventDefault(); loadGroups(); }}>
            <input type="search" bind:value={query} aria-label={t('Search a group of the directory')} placeholder={t('Search a group of the directory…')} />
            <button type="submit" class="sp-btn sm">{t('Search')}</button>
          </form>
          {#if groupsLoading}
            <p class="sp-note"><span class="spinner-border spinner-border-sm" aria-hidden="true"></span> {t('Reading the directory…')}</p>
          {:else if groupsError}
            <p class="sp-note warn">{groupsError}</p>
          {:else if groups.length === 0}
            <p class="sp-note">{t('No group found. The first inventory of the directory can take a moment: search again shortly.')}</p>
          {:else}
            <div class="sp-list">
              {#each groups as group (group.key)}
                <label class="sp-pick">
                  <input type="checkbox" checked={Boolean(picked[group.key])} onchange={(event) => togglePick(group, event.currentTarget.checked)} />
                  <span><strong>{group.title}</strong><small class="mono">{group.item.dn ?? ''}</small></span>
                </label>
              {/each}
            </div>
          {/if}
          {#if pickedGroups.length}
            <p class="sp-note tip">{t('{count} group(s) selected.', { count: pickedGroups.length })}</p>
          {/if}
        {:else if current === 'roles'}
          {#if pickedGroups.length}
            <div class="sp-list">
              {#each pickedGroups as group (group.key)}
                <div class="sp-pick static">
                  <span><strong>{group.title}</strong></span>
                  <select aria-label={t('Role of {name}', { name: group.title })} bind:value={picked[group.key].role}>
                    <option value="platform_admin">{t('Administrator')}</option>
                    <option value="user">{t('User')}</option>
                  </select>
                </div>
              {/each}
            </div>
            {#if admins === 0}
              <p class="sp-note warn">{t('No administrator group: only the local account will be able to administer. Choose one so as not to depend on it.')}</p>
            {/if}
          {:else}
            <p class="sp-note">{t('The groups of this step are already imported. Their roles can be changed in Identities.')}</p>
          {/if}
          {#if gov}
            <p class="sp-note">{t('The guardian role is not given here: it is given folder by folder, with a minimum of guardians per folder.')}</p>
          {/if}
        {:else if current === 'folders'}
          {#if sharesLoading}
            <p class="sp-note"><span class="spinner-border spinner-border-sm" aria-hidden="true"></span> {t('Reading the shares…')}</p>
          {:else if sharesError}
            <p class="sp-note warn">{sharesError}</p>
          {:else if shares.length === 0}
            <p class="sp-note">{t('No share found on this server.')}</p>
          {:else}
            <div class="sp-list">
              {#each shares as share (share)}
                <label class="sp-pick">
                  <input type="checkbox" bind:checked={pickedShares[share]} />
                  <span><strong>{share.split('\\').filter(Boolean).pop()}</strong><small class="mono">{share}</small></span>
                </label>
              {/each}
            </div>
          {/if}
          {#if gov && !directorySkipped}
            <div>
              <h3 class="sp-sub">{t('Guardians of these folders')}</h3>
              <p class="sp-lead sp-lead--tight">{t('Choose them now or later, folder by folder; a folder without guardian has its requests decided by the administrators.')} {t('Guardians decide on the access requests of their folders.')}</p>
            </div>
            <form class="sp-search" onsubmit={(event) => { event.preventDefault(); loadPeople(); }}>
              <input type="search" bind:value={peopleQuery} aria-label={t('Search a person of the directory')} placeholder={t('Search a person of the directory…')} />
              <button type="submit" class="sp-btn sm">{t('Search')}</button>
            </form>
            {#if peopleLoading}
              <p class="sp-note"><span class="spinner-border spinner-border-sm" aria-hidden="true"></span> {t('Reading the directory…')}</p>
            {:else if people.length === 0}
              <p class="sp-note">{t('Nobody found.')}</p>
            {:else}
              <div class="sp-list">
                {#each people as person (person.key)}
                  <label class="sp-pick">
                    <input type="checkbox" checked={Boolean(guardians[person.key])} onchange={(event) => toggleGuardian(person, event.currentTarget.checked)} />
                    <span><strong>{person.title}</strong><small class="mono">{person.item.username ?? ''}</small></span>
                  </label>
                {/each}
              </div>
            {/if}
            {#if guardianList.length}
              <p class="sp-note tip">{guardianList.map((person) => person.title).join(', ')}</p>
            {/if}
          {/if}
        {:else}
          <div class="sp-checks">
            <div><span>{t('Modules')}</span><i class="ok">{moduleNames}</i></div>
            <div><span>{t('Zone')}</span><i class="ok">{zone.name}</i></div>
            <div><span>{t('Directory')}</span><i class="ok">{directorySkipped ? t('None: local accounts') : directory.name}</i></div>
            <div><span>{t('File server')}</span><i class="ok">{serverSkipped ? t('Later, in Servers') : server.name}</i></div>
            <div><span>{t('Folders')}</span><i class="ok">{foldersCreated}</i></div>
          </div>
          <div class="sp-row">
            {#if modules.fives && !gov}
              <button type="button" class="sp-btn pri" disabled={busy} onclick={() => finish('/five-s')}>{t('Open the 5S')}</button>
              <button type="button" class="sp-btn" disabled={busy} onclick={() => finish('/storage-roots')}>{t('See my folders')}</button>
            {:else}
              <button type="button" class="sp-btn pri" disabled={busy} onclick={() => finish('/storage-roots')}>{t('See my folders')}</button>
            {/if}
            <button type="button" class="sp-btn" disabled={busy} onclick={() => finish('/dashboard')}>{t('Go to the dashboard')}</button>
          </div>
        {/if}

        {#if errorMessage}<p class="sp-note bad" role="alert">{errorMessage}</p>{/if}
      </div>

      <div class="sp-foot">
        <span>
          {#if current === 'done'}
            {t('This setup will not be shown again. Each setting stays editable in its menu.')}
          {:else if (current === 'directory' && !directoryTested) || (current === 'server' && !serverTested)}
            {t('Test the connection to continue.')}
          {:else}
            {t('Each step is saved: you will resume here at your next sign-in.')}
          {/if}
        </span>
        {#if at > 0}<button type="button" class="sp-btn" disabled={busy} onclick={() => goToStep(at - 1)}>{t('Back')}</button>{/if}
        {#if current === 'directory'}
          <button type="button" class="sp-btn" disabled={busy || testing} onclick={() => skipStep('directory')} title={t('Local accounts only: the directory is added later in Directories')}>{t('Skip: local accounts')}</button>
        {/if}
        {#if current === 'server'}
          <button type="button" class="sp-btn" disabled={busy || testing} onclick={() => skipStep('server')} title={t('The file server is added later in Servers, then its folders')}>{t('Skip: later')}</button>
        {/if}
        {#if current === 'folders'}
          <button type="button" class="sp-btn" disabled={busy} onclick={skipFolders}>{t('Skip for now')}</button>
        {/if}
        {#if current !== 'done'}
          <button type="button" class="sp-btn pri" disabled={!canContinue || busy} onclick={next}>{busy ? t('Saving…') : t('Continue')}</button>
        {/if}
      </div>
    </section>
  </main>

  <aside class="sp-panel sp-built" aria-label={t('What is in place')}>
    <h3>{t('What is in place')}</h3>
    {#each placed as node}
      <div class="sp-node" class:empty={!node.value} class:on={node.step === at}>
        <small>{node.label}</small>
        <strong>{node.value || t('Not yet')}</strong>
      </div>
    {/each}
  </aside>
</div>

<style>
  .sp { display: flex; gap: 18px; align-items: flex-start; min-height: 100vh; max-width: 1480px; margin: 0 auto; padding: 24px 28px 36px; }
  .sp-path { flex: 0 0 300px; display: flex; flex-direction: column; gap: 22px; }
  .sp-brand { display: flex; align-items: center; gap: 12px; }
  .sp-brand b { width: 40px; height: 40px; border-radius: 12px; background: var(--b2s-accent); color: var(--b2s-on-accent); display: flex; align-items: center; justify-content: center; font-weight: 700; }
  .sp-brand strong { font-size: 18px; font-weight: 600; letter-spacing: -.01em; }
  .sp-path h1 { margin: 0; font-size: 38px; line-height: 1.05; font-weight: 600; letter-spacing: -.03em; }
  .sp-path h1 mark { background: var(--b2s-color-neutral-soft); color: inherit; padding: 0 .14em; border-radius: .14em; -webkit-box-decoration-break: clone; box-decoration-break: clone; }
  .sp-path > p { margin: 0; color: var(--b2s-color-text-muted); font-size: 15px; }
  .sp-mods { display: grid; grid-template-columns: 1fr 1fr; gap: 12px; }
  .sp-mod { position: relative; display: flex; gap: 14px; align-items: flex-start; padding: 18px; border: 1px solid var(--b2s-color-border); border-radius: 14px; background: var(--b2s-color-surface); cursor: pointer; transition: border-color .15s, box-shadow .15s; }
  .sp-mod:hover { border-color: var(--b2s-color-border-strong); }
  .sp-mod.on { border-color: var(--b2s-accent); box-shadow: 0 0 0 3px color-mix(in srgb, var(--b2s-accent) 25%, transparent); }
  .sp-mod input { position: absolute; top: 16px; right: 16px; width: 18px; height: 18px; accent-color: var(--b2s-accent); }
  .sp-mod > i { font-size: 24px; color: var(--b2s-color-heading); }
  .sp-mod span { display: flex; flex-direction: column; gap: 6px; padding-right: 24px; }
  .sp-mod strong { font-weight: 600; }
  .sp-mod small { color: var(--b2s-color-text-muted); font-size: 13px; line-height: 1.45; }
  .sp-tag { align-self: flex-start; font-style: normal; font-size: 12px; padding: 2px 8px; border-radius: 999px; background: var(--b2s-color-neutral-soft); color: var(--b2s-color-text-muted); }
  .sp-tag.ok { background: var(--b2s-color-success-soft); color: var(--b2s-color-success); }
  .sp-key { display: flex; gap: 12px; align-items: flex-end; }
  .sp-key .sp-f { flex: 1; }
  .sp-key textarea { font-family: var(--b2s-font-mono, monospace); resize: vertical; padding: 10px 12px; }
  .sp-steps { list-style: none; margin: 0; padding: 0; display: flex; flex-direction: column; }
  .sp-step { width: 100%; display: flex; align-items: flex-start; gap: 12px; padding: 10px; border: 0; border-radius: 12px; background: none; color: inherit; text-align: left; cursor: pointer; }
  .sp-step:disabled { cursor: default; }
  .sp-step:not(:disabled):hover { background: var(--b2s-color-neutral-soft); }
  .sp-step.cur { background: var(--b2s-color-surface); box-shadow: 0 1px 2px rgba(18, 59, 73, .05), 0 8px 24px rgba(18, 59, 73, .06); }
  .sp-pip { flex: none; width: 28px; height: 28px; border-radius: 50%; display: flex; align-items: center; justify-content: center; font-size: 12px; font-weight: 600; background: var(--b2s-color-neutral-soft); color: var(--b2s-color-text-muted); }
  .cur .sp-pip { background: var(--b2s-accent); color: var(--b2s-on-accent); }
  .done .sp-pip { background: var(--b2s-color-success); color: #fff; }
  .skip .sp-step { opacity: .6; }
  .sp-step strong { display: block; font-weight: 500; }
  .sp-step small { display: block; color: var(--b2s-color-text-muted); font-size: 12px; }
  .sp-stage { flex: 1 1 520px; min-width: 0; }
  .sp-panel { background: var(--b2s-color-surface); border: 1px solid var(--b2s-color-border); border-radius: 18px; box-shadow: 0 1px 2px rgba(18, 59, 73, .05), 0 8px 24px rgba(18, 59, 73, .06); }
  .sp-form { padding: 26px 28px; display: flex; flex-direction: column; gap: 20px; }
  .sp-count { font-size: 12px; color: var(--b2s-color-text-muted); }
  .sp-form h2 { margin: 3px 0 0; font-size: 30px; line-height: 1.1; font-weight: 600; letter-spacing: -.025em; }
  .sp-lead { margin: 7px 0 0; max-width: 62ch; color: var(--b2s-color-text-muted); font-size: 15px; }
  .sp-sub { margin: 4px 0 0; font-size: 16px; font-weight: 600; }
  .sp-lead--tight { margin-top: 2px; font-size: 13px; }
  .sp-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(240px, 1fr)); gap: 14px; }
  .sp-f { display: flex; flex-direction: column; gap: 6px; min-width: 0; margin: 0; font-weight: 500; font-size: 13px; }
  .wide { grid-column: 1 / -1; }
  .sp-f input, .sp-f :global(textarea), .sp-pick select { width: 100%; min-height: 44px; padding: 0 12px; border-radius: 12px; border: 1px solid var(--b2s-color-border); background: var(--b2s-color-surface); color: inherit; font-size: 14px; font-weight: 400; }
  .sp-f :global(textarea) { padding: 10px 12px; font-family: var(--b2s-font-mono, monospace); font-size: 12px; resize: vertical; }
  .sp-f input.mono { font-family: var(--b2s-font-mono, monospace); font-size: 13px; }
  .sp-f :global(small) { font-weight: 400; color: var(--b2s-color-text-muted); font-size: 12px; }
  .sp-switch { display: flex; align-items: center; gap: 10px; margin: 0; cursor: pointer; }
  .sp-switch input { width: 18px; height: 18px; accent-color: var(--b2s-color-success); }
  .sp-row { display: flex; flex-wrap: wrap; gap: 10px; }
  .sp-seg { display: inline-flex; gap: 3px; padding: 3px; border-radius: 12px; background: var(--b2s-color-neutral-soft); }
  .sp-seg button { min-height: 38px; padding: 0 14px; border: 0; border-radius: 9px; background: transparent; color: var(--b2s-color-text-muted); cursor: pointer; }
  .sp-seg button.on { background: var(--b2s-color-surface); color: var(--b2s-color-text); box-shadow: 0 1px 2px rgba(18, 59, 73, .12); }
  .sp-btn { white-space: nowrap; min-height: 44px; padding: 0 16px; border-radius: 12px; border: 1px solid var(--b2s-color-border); background: var(--b2s-color-surface); color: inherit; font-weight: 500; cursor: pointer; }
  .sp-btn.sm { min-height: 36px; font-size: 13px; }
  .sp-btn:disabled { opacity: .5; cursor: default; }
  .sp-btn.pri { background: var(--b2s-accent); border-color: var(--b2s-accent); color: var(--b2s-on-accent); font-weight: 600; }
  .sp-test { display: flex; flex-direction: column; gap: 12px; align-items: flex-start; }
  .sp-checks { align-self: stretch; display: flex; flex-direction: column; border: 1px solid var(--b2s-color-border); border-radius: 14px; overflow: hidden; }
  .sp-checks div { display: flex; flex-wrap: wrap; justify-content: space-between; gap: 10px; padding: 10px 14px; }
  .sp-checks div + div { border-top: 1px solid var(--b2s-color-border); }
  .sp-checks i { font-style: normal; font-size: 12px; font-weight: 500; padding: 3px 9px; border-radius: 999px; }
  .sp-checks i.ok { background: var(--b2s-color-success-soft); color: var(--b2s-color-success); }
  .sp-checks i.bad { background: var(--b2s-color-danger-soft); color: var(--b2s-color-danger); }
  .sp-note { margin: 0; padding: 12px 14px; border-radius: 12px; background: var(--b2s-color-neutral-soft); color: var(--b2s-color-text-muted); }
  .sp-note.warn { background: var(--b2s-color-warning-soft); color: var(--b2s-color-warning); }
  .sp-note.bad { background: var(--b2s-color-danger-soft); color: var(--b2s-color-danger); }
  .sp-note.tip { background: var(--b2s-color-success-soft); color: var(--b2s-color-success); }
  .sp-search { display: flex; align-items: center; gap: 10px; min-height: 44px; padding: 0 4px 0 14px; border-radius: 12px; border: 1px solid var(--b2s-color-border); }
  .sp-search input { flex: 1; min-width: 0; border: 0; outline: 0; background: transparent; color: inherit; }
  .sp-list { display: flex; flex-direction: column; max-height: 420px; overflow-y: auto; border: 1px solid var(--b2s-color-border); border-radius: 14px; }
  .sp-pick { display: flex; align-items: center; gap: 12px; margin: 0; padding: 10px 14px; cursor: pointer; }
  .sp-pick.static { cursor: default; justify-content: space-between; }
  .sp-pick + .sp-pick { border-top: 1px solid var(--b2s-color-border); }
  .sp-pick input { width: 18px; height: 18px; accent-color: var(--b2s-color-success); }
  .sp-pick span { min-width: 0; }
  .sp-pick strong { display: block; font-weight: 500; }
  .sp-pick small { color: var(--b2s-color-text-muted); font-size: 12px; overflow-wrap: anywhere; }
  .sp-pick select { width: auto; min-height: 38px; }
  .sp-foot { display: flex; align-items: center; gap: 8px; padding: 14px 28px; border-top: 1px solid var(--b2s-color-border); }
  .sp-foot span { flex: 1 1 auto; font-size: 12px; color: var(--b2s-color-text-muted); }
  .sp-built { flex: 0 0 300px; padding: 20px; display: flex; flex-direction: column; gap: 12px; }
  .sp-built h3 { margin: 0; font-size: 16px; font-weight: 600; }
  .sp-node { padding: 11px 13px; border-radius: 14px; border: 1px solid var(--b2s-color-border); }
  .sp-node small { display: block; font-size: 12px; color: var(--b2s-color-text-muted); }
  .sp-node strong { display: block; font-weight: 500; overflow-wrap: anywhere; }
  .sp-node.empty { border-style: dashed; color: var(--b2s-color-text-muted); }
  .sp-node.empty strong { font-weight: 400; color: var(--b2s-color-text-muted); }
  .sp-node.on { background: var(--b2s-accent-soft); border-color: var(--b2s-accent); }
</style>
