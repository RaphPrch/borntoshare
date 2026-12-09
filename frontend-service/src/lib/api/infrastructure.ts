// Advanced Settings › Infrastructure (core-service /infrastructure, platform administrators)
import type { FetchLike } from './client';
import { apiDelete, apiDeleteData, apiGetData, apiGetList, apiPatchData, apiPost, apiPostData, apiPut, apiPutData } from './client';

export type HealthStatus = 'healthy' | 'degraded' | 'down' | 'unknown';

export type HistoryPoint = { status: HealthStatus; latency_ms: number | null; at: string };

export type InfraComponent = {
  component: string;
  label: string;
  category: string;
  status: HealthStatus;
  stale: boolean;
  latency_ms: number | null;
  message: string | null;
  checked_by: string | null;
  checked_at: string | null;
  details: Record<string, unknown>;
  uptime_24h: number | null;
  history: HistoryPoint[];
};

export type InfraWorker = {
  id: number;
  name: string;
  host: string;
  port: number;
  use_tls: boolean;
  verify_tls: boolean;
  is_enabled: boolean;
  status: HealthStatus;
  last_check_at: string | null;
  last_seen_at: string | null;
  last_message: string | null;
  version: string | null;
  hostname: string | null;
  max_scope: string | null;
  has_password: boolean;
  agent_url: string;
  details: {
    worker_processes?: number;
    uptime_seconds?: number;
    broker?: { reachable?: boolean; latency_ms?: number; queues?: Record<string, number> };
    ldap_tls_verify?: boolean;
    ldap_ca_file_present?: boolean;
    agent_tls?: boolean;
  };
};

export type WorkerInput = {
  name: string;
  host: string;
  port: number;
  use_tls: boolean;
  verify_tls: boolean;
  is_enabled?: boolean;
};

export type AgentCheck = { status: HealthStatus; message: string; latency_ms: number | null; details: InfraWorker['details'] };

/** The connection in use (read only: .env and the secret of the account, set by the wizard and make deploy). */
export type DatabaseInfo = {
  host: string;
  port: number;
  name: string;
  logging_name: string;
  user: string;
  migrate_user: string;
  password_from: 'secret' | 'env';
  ok?: boolean;
  message?: string;
  version?: string;
  latency_ms?: number;
  tables?: number;
  logging_tables?: number;
  missing_tables?: string[];
  grants?: string[];
  schema_rights?: boolean;
};

/** Advanced settings › Installation (read only): how this BornToShare is installed, from make deploy. */
export type InstallationInfo = {
  version: string;
  mode: 'containers' | 'hybrid' | 'native';
  deployed_at: string | null;
  address: { origin: string | null; scheme: 'http' | 'https' | null; host: string | null; port: number | null };
  web: { published_by: 'proxy' | 'local' | 'annex'; server_name: string | null; annex_host: string | null };
  /** The certificate the users get, read from the public address (HTTPS only) */
  certificate:
    | null
    | { ok: false; error: string }
    | {
        ok: true;
        subject: string;
        issuer: string;
        self_signed: boolean;
        names: string[];
        covers_host: boolean;
        not_after: string;
        days_left: number;
        state: 'valid' | 'expiring' | 'expired';
      };
  setup: { completed?: boolean; completed_at?: string | null; directory_skipped?: boolean; server_skipped?: boolean };
};

export type ScheduleTask = 'health_check' | 'data_sync' | 'access_expiry' | 'dfs_read' | 'policies';

export type InfraSchedule = {
  task: ScheduleTask;
  is_enabled: boolean;
  interval_minutes: number;
  options: { snapshots?: boolean; shares?: boolean; acl_drift?: boolean };
  last_run_at: string | null;
  next_run_at: string | null;
  last_status: 'running' | 'success' | 'partial' | 'failed' | null;
  last_message: string | null;
  last_summary: Record<string, unknown>;
};

export type InfraService = {
  id: number;
  component_key: string;
  label: string;
  category: string;
  check_kind: 'http' | 'tcp';
  target: string;
  is_builtin: boolean;
  is_enabled: boolean;
};

export type ServiceInput = Pick<InfraService, 'label' | 'category' | 'check_kind' | 'target' | 'is_enabled'>;

export type InfraOverview = {
  components: InfraComponent[];
  summary: Record<HealthStatus, number> & { total: number };
  generated_at: string;
  workers: InfraWorker[];
  schedules: InfraSchedule[];
  database: DatabaseInfo;
};

export const getInfraOverview = (fetchFn: FetchLike) => apiGetData<InfraOverview>(fetchFn, '/infrastructure/overview');

export type DiagnosticResult = 'ok' | 'warning' | 'error' | 'unknown';
export type DiagnosticSeverity = 'info' | 'low' | 'medium' | 'high' | 'critical';
export type DiagnosticCheck = {
  code: string;
  area: string;
  result: DiagnosticResult;
  severity: DiagnosticSeverity;
  values: Record<string, unknown>;
};
export type DiagnosticReport = {
  checks: DiagnosticCheck[];
  summary: Record<DiagnosticResult, number> & { total: number };
  generated_at: string;
};

/** The checks of the installation, run now by the core (read only, never a secret) */
export const getDiagnostics = (fetchFn: FetchLike) =>
  apiGetData<DiagnosticReport>(fetchFn, '/infrastructure/diagnostics');


export const testWorker = (fetchFn: FetchLike, body: WorkerInput & { worker_id?: number }) =>
  apiPostData<AgentCheck>(fetchFn, '/infrastructure/workers/test', body, { timeoutMs: 20000 });
export const createWorker = (fetchFn: FetchLike, body: WorkerInput) =>
  apiPostData<InfraWorker>(fetchFn, '/infrastructure/workers', body, { timeoutMs: 20000 });
export const updateWorker = (fetchFn: FetchLike, id: number, body: Partial<WorkerInput>) =>
  apiPatchData<InfraWorker>(fetchFn, `/infrastructure/workers/${id}`, body);
export const deleteWorker = (fetchFn: FetchLike, id: number) => apiDeleteData<{ ok: boolean }>(fetchFn, `/infrastructure/workers/${id}`);
export const checkWorker = (fetchFn: FetchLike, id: number) =>
  apiPostData<InfraWorker>(fetchFn, `/infrastructure/workers/${id}/check`, {}, { timeoutMs: 20000 });

export const updateSchedule = (
  fetchFn: FetchLike,
  task: ScheduleTask,
  body: { is_enabled?: boolean; interval_minutes?: number; options?: InfraSchedule['options'] }
) => apiPutData<InfraSchedule>(fetchFn, `/infrastructure/schedules/${task}`, body);
export const runSchedule = (fetchFn: FetchLike, task: ScheduleTask) =>
  apiPostData<{ task: ScheduleTask; status: string; message: string }>(fetchFn, `/infrastructure/schedules/${task}/run`, {}, { timeoutMs: 60000 });

export const listInfraServices = (fetchFn: FetchLike) => apiGetList<InfraService>(fetchFn, '/infrastructure/services');
// The mutations answer with the full list; callers reload it with listInfraServices
export const createInfraService = (fetchFn: FetchLike, body: ServiceInput) =>
  apiPost<unknown>(fetchFn, '/infrastructure/services', body);
export const updateInfraService = (fetchFn: FetchLike, id: number, body: ServiceInput) =>
  apiPut<unknown>(fetchFn, `/infrastructure/services/${id}`, body);
export const deleteInfraService = (fetchFn: FetchLike, id: number) =>
  apiDelete<unknown>(fetchFn, `/infrastructure/services/${id}`);

// ---- SSO providers (Keycloak)

export type RoleMapping = { value: string; role: string };

export type SsoProvider = {
  id: number;
  identity_source_id: number | null;
  name: string;
  base_url: string;
  realm: string;
  client_id: string;
  scopes: string;
  username_claim: string;
  roles_claim: string;
  role_mapping: RoleMapping[];
  default_role: string | null;
  link_existing_identities: boolean;
  button_label: string | null;
  verify_tls: boolean;
  is_enabled: boolean;
  status: HealthStatus;
  last_check_at: string | null;
  last_message: string | null;
  has_client_secret: boolean;
  issuer_hint: string;
};

export type SsoProviderInput = Omit<SsoProvider, 'id' | 'identity_source_id' | 'status' | 'last_check_at' | 'last_message' | 'has_client_secret' | 'issuer_hint'> & {
  client_secret_ref?: string | null;
  public_client?: boolean;
};

export type SsoTestResult = {
  ok: boolean;
  message: string;
  code?: string;
  issuer?: string;
  authorization_endpoint?: string;
  token_endpoint?: string;
  client_check?: string;
};

export const listSsoProviders = (fetchFn: FetchLike) =>
  apiGetData<{ providers: SsoProvider[]; roles: { code: string; label: string }[] }>(fetchFn, '/infrastructure/sso');
export const createSsoProvider = (fetchFn: FetchLike, body: SsoProviderInput) => apiPostData<SsoProvider>(fetchFn, '/infrastructure/sso', body);
export const updateSsoProvider = (fetchFn: FetchLike, id: number, body: SsoProviderInput) =>
  apiPutData<SsoProvider>(fetchFn, `/infrastructure/sso/${id}`, body);
export const deleteSsoProvider = (fetchFn: FetchLike, id: number) => apiDeleteData<{ ok: boolean }>(fetchFn, `/infrastructure/sso/${id}`);
export const recordSsoStatus = (fetchFn: FetchLike, id: number, status: 'healthy' | 'down', message: string) =>
  apiPostData<{ ok: boolean }>(fetchFn, `/infrastructure/sso/${id}/status`, { status, message });
/** Run by auth-service, which holds the client secret */
export const testSsoProvider = (
  fetchFn: FetchLike,
  body: { provider_id?: number; base_url?: string; realm?: string; client_id?: string; client_secret_ref?: string | null; verify_tls: boolean }
) => apiPost<SsoTestResult>(fetchFn, '/auth/sso/test', body, { timeoutMs: 20000 });
