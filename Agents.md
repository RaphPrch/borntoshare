# AGENTS.md

## Project: BornToShare

BornToShare is a data governance application with a SvelteKit frontend (which also acts as the API gateway), FastAPI services (auth, core, capsule-runner, wizard), PostgreSQL, Keycloak/AD/local authentication, and capsule-based execution.

## Working rules

Work in small, controlled changes.

Before modifying files:
- If the task touches more than 3 files, first provide a short plan.
- List the files you intend to modify.
- Do not modify files outside the requested scope.

Coding rules:
- Prefer minimal diffs.
- Do not perform global refactors unless explicitly requested.
- Do not rename components, routes, services, or API contracts unless explicitly requested.
- Do not change the visual theme unless requested.
- Do not remove existing behavior unless requested.
- Do not generate long explanations unless asked.

## Architecture rules

Frontend:
- SvelteKit SSR.
- Browser code must call relative `/api/*` routes only.
- Browser code must not call core-service or auth-service directly; the SvelteKit server (BFF) routes `/api/*` to them.
- Keep login and change-password pages in the frontend.
- Respect existing UI components and CSS tokens.
- Buttons: `b2s-btn` + one variant (`b2s-btn-primary|secondary|ghost|danger|danger-outline|warning`, sizes `b2s-btn-sm`, `b2s-btn-icon`) from `lib/styles/buttons.css`, or `EntityActionButton`. Modals on `AppModal`, side panels on `Drawer`, tabs on `Tabs`. No new Bootstrap classes (`bootstrap-subset.css` only keeps what is still used).
- Texts go through `t()` from `#lib/i18n/index.ts` (French and English): `t('Save changes')`, `t('{count} roots', { count })`. The English text is the key; add its French translation to `lib/i18n/locales/fr.json` (a source text written in French goes to `en.json` instead). Never translate data sent to the API (activity messages, codes) or values compared in code; translate labels at render time, not in module-level constants.
- Follow the `src/lib` layout and shared helpers described in `frontend-service/docs/structure.md`.
- One shared component or class per element (fields `b2s-input`, `SegmentedFilter`, `StatusBadge`, `b2s-stat-tile`, `ShowMore`, `b2s-link-btn`, `EmptyStateInline`): see `frontend-service/docs/ui-conventions.md`. Report failures with `reportUiError`; every audited event needs a wording in `lib/activity/templates.ts`.
- No glassmorphism.
- Navigation lives in `lib/components/layout/nav.ts` (sections Workspace, Governance, Storage Intelligence, Administration): a new page joins an existing entry (its `also` prefixes, or one of its `tabs`) rather than adding a menu item. Menu names stay in English in both languages.
- Page heads use the classes of `lib/styles/v2.css` (`v2-head`, `v2-stats`, `v2-list`…), entity consoles `EntityHeader`; in-page tabs are `Tabs` (drawn as `v2-tabs`, like the menu sections). Pages use `padding: var(--b2s-page-padding)`.
- Lists offer a right-click menu (`ContextMenu`) with the row's actions, also reachable by a visible button.
- Typography and radius only from `lib/styles/tokens.css`: system font (`--b2s-font-sans`, `--b2s-font-mono` for paths, DNs and IDs only), sizes `--b2s-fs-xs|sm|md|lg|xl|2xl|page-title|console-title`, radius `--b2s-radius-sm|md|lg|pill`.
- Keep the BornToShare theme (« teal / petrol », defined once in `lib/styles/tokens.css`): pick a color by its role token, never a raw value; the roles are listed in `frontend-service/docs/ui-conventions.md` (Colors). No dark theme.

Shared Python code (`shared/b2s_common`):
- Code needed by several Python services lives once in `shared/b2s_common` (secret files, Windows names, job contracts), never copied into a service. It sits beside `app/` in each image and native installation and is imported as `b2s_common`; the `conftest.py` at the root of each service puts it on the path for the tests.

Gateway (frontend BFF):
- There is no separate gateway service: the SvelteKit server is the only public API entrypoint.
- Routing of `/api/*` to auth-service or core-service lives in `frontend-service/src/lib/server/service-routes.ts`; service URLs come from `B2S_AUTH_URL`, `B2S_CORE_URL`. Orchestration paths (`/access-requests/bulk`, `/identity/{search,import,snapshots,jobs,discover}`, `/admin/jobs`, `/probes`) go to core-service under `/governance`.
- `/api/auth/*` goes to auth-service; `/api/internal/*` is never exposed.
- Preserve session cookie behavior.
- `ORIGIN` must be the public URL of the app: SvelteKit rejects cross-site form POSTs (CSRF) against it, and the principal cookie is `Secure` when it is HTTPS.

core-service (`core-service/`, all business data and orchestration):
- Layout of `app/`: `core/` (config, db, logging, errors, internal auth, `direct_call.py`, `values.py`), `data/` (`models/`, `repositories/`: all SQL), `services/` (business logic), `schemas/`, `api/` (routes, mounted under `/api`), `api/governance/` (orchestration routes, mounted under `/api/governance`), `jobs/` (Dramatiq broker, job contracts, QUEUED watchdog).
- Only `data/` and services touch the database. Use SQLAlchemy 2.x.
- Orchestration (`api/governance/`: access requests, identity imports, probes, AD groups) publishes provisioning jobs to Dramatiq. It calls route handlers directly (`core/direct_call.call_route`: own DB session, payload validated into the handler's model, no HTTP) or services; it never imports `app.data` or opens DB sessions, and only `app/main.py` mounts it (both enforced by `test_architecture_guardrails.py`).
- Service-to-service auth lives in `core/internal_auth.py` only (one shared `X-Internal-Token`, required on every core-service request but `/health`; scoped routes also read `X-Service-Name` / `X-Service-Scope`). The BFF sends it on every upstream call; a middleware of core-service refuses any request without it.
- Settings live in `core/config.py` only; `CAPSULE_BROKER_URL` is required at startup.
- Shared helpers: response envelopes `ui_data`/`ui_list`/`ui_action` (`api/_helpers.py`), value helpers (`core/values.py`), shared pydantic rules `SecretRefRules`/`ProbeStatusRules` (`schemas/common.py`). Reuse them instead of re-implementing.
- core-service never talks LDAP or SMB: directory and file-server work runs as capsule-runner jobs.
- A new worker action is declared in `capsule-runner/app/core/action_registry.py`, `scope_guard.py`, `shared/b2s_common/job_contracts.py` (one file for both services), and `core-service/app/services/probe_service.py` (template and job type); `test_action_wiring.py` (core and worker) fails when one is missing. Windows name rules live in `shared/b2s_common/windows_names.py`.
- A new SQL pack goes to `wizard-ui/backend/app/sql/schema/` (or `views/`, `indexes/`); its order is the one of `wizard-ui/backend/app/migrations_runner.py` (`pack_files`), used by the wizard and by `make deploy` through `db_tool.py`. Packs are replayed on every deploy, so each one must apply again after the later ones.

Authorization:
- The frontend BFF (`lib/server/bff/proxy.ts`) is the only client of the APIs: it drops every identity and service header sent by the browser, sets them from the session, and refuses `/api/*` without a session (sign-in routes excepted).
- core-service trusts `x-roles` and `x-identity-id`, so it must stay on the internal network, and every route checks its own rights: guards `admin_only`, `admin_or_internal`, `admin_or_guardian`, `signed_in_or_internal` and `require_storage_root_access` (`services/authorization.py`). A new route gets one; `tests/test_route_authorization.py` lists them.
- A guardian acts on the storage roots they govern, and their probes target a root by id only.
- Sign-in: `services/login_throttle.py` refuses attempts after 5 wrong passwords in 15 min (identifier + address) or 50 from an address (`LOGIN_THROTTLE_*`).

Auth:
- Keep `b2s_session` cookie behavior.
- Support local, AD, dev, and optional Keycloak.
- Do not force Keycloak-only authentication.
- `PRINCIPAL_SIGNING_KEY` is mandatory: auth-service (at startup) and the production frontend (at first use) refuse the built-in key. There is no dev or prod mode (`APP_ENV`, `WIZARD_MODE`) and a single internal-token mode (the shared `INTERNAL_TOKEN`).

Access model:
- Use “Access Profiles”, not “Permission Packs”.
- Keep AD group names abstracted from the user-facing UI.
- Do not expose raw AD implementation details in the main user flow.

Capsules:
- Capsules are agentless.
- capsule-runner talks to targets over protocols only: LDAP/LDAPS (`ldap3`) for AD, SMB (Samba `smbclient`, `smbcacls`, `rpcclient`) for shares, NTFS ACLs and DFS (netdfs), and WinRM/PSRP on 5985 (`app/shared/winrm.py`) for measures, sensitivity listing and FSRM quotas. WinRM is Kerberos only: no NTLM, no CredSSP, no Kerberos delegation; the ticket comes from `kinit` in a per-call cache, the session runs in a child process. No SSH.
- Service accounts keep least privilege (`docs/droits-ad.md`): only the provisioning account writes in AD (create groups, write `member`, in the groups OU only). A feature that needs a new AD right documents it there first.
- Capsule execution must remain isolated from the main application network.
- Job queue: Dramatiq over Valkey. Valkey is a service of the root `podman-compose.yml`, password-protected (podman secret `b2s_valkey`, read through `VALKEY_PASSWORD_FILE`), with no published port, on the `b2s-jobs` network shared only by core-service (publishes jobs) and capsule-runner (Dramatiq worker).
- Never put passwords on a command line: Samba tools (smbclient, smbcacls, rpcclient) go through `run_samba` (`capsule-runner/app/shared/samba_auth.py`), which uses a temporary auth file.

Database (PostgreSQL 17, driver psycopg2, SQL packs in `wizard-ui/backend/app/sql/`):
- Write PostgreSQL: `ON CONFLICT (key) DO UPDATE` (qualify the columns of the target in its expressions), `RETURNING id` (never `lastrowid`), `LOCALTIMESTAMP` for « now » (sessions are UTC, columns are naive `TIMESTAMP` in UTC), `(:n * INTERVAL '1 day')`, `CAST(col AS JSONB) #>> '{a,b}'` for JSON stored as `TEXT` (double the braces in an f-string), advisory locks (`app/services/named_lock.py`). Text columns are `CITEXT` (comparisons case-insensitive), flags `SMALLINT` 0/1 (`IntBool` in the ORM, a Python bool is sent as 1/0).
- A failed statement aborts the whole transaction in PostgreSQL: never swallow a SQL error and go on with the same session (rollback, or a `begin_nested()` savepoint around a best-effort statement).
- The 5S module (`fives-service/`, `fives-scanner/`, `wizard-ui/backend/app/sql/fives*/`) is licensed and lives in its own private repository: it is gitignored here and must never be committed to this public repository. Its screens (`frontend-service/src/routes/(app)/five-s`) are versioned here.
- Passwords are podman secrets mounted as files (`NAME_FILE`, read by `b2s_common/secret_files.py`; the 5S module keeps a copy of it), never in `.env`. SQL accounts: `b2s_migrate` (schema, packs), `b2s_core` and `b2s_fives` (read/write only): a runtime CREATE/ALTER fails, put it in a pack.
- There is no Alembic. `wizard-ui/backend/app/migrations_runner.py` applies `schema/` → `views/` → `indexes/`; the logging DB has its own `logging/schema` + `logging/indexes`. Every file must be idempotent: the runner re-applies the whole pack.
- PostgreSQL is always external: never download nor install a PostgreSQL binary (server, client, or the `postgres` image) in the product. The scripts reach the database through `db_tool.py` (`b2s_dbtool` in `scripts/lib.sh`); only `make backup`/`make restore` use a `pg_dump`/`psql` that the host already has.
- Tables, unique keys, foreign keys (in `DO $$ … EXCEPTION WHEN duplicate_object` blocks) and `b2s_touch` triggers (the former `ON UPDATE CURRENT_TIMESTAMP`): `schema/010_schema.sql`; initial rows: `schema/020_seed.sql` (`ON CONFLICT DO NOTHING`); other indexes: `CREATE INDEX IF NOT EXISTS` in `indexes/020_indexes.sql`. `scripts/deploy.sh` replays every pack in one transaction per database.
- Before v1 there are no migrations: the pack describes the whole schema and the database is recreated from it (re-run the wizard on an empty database). Removing an object = deleting its definition.
- Only create a view that code reads; `core-service/app/core/db.py` lists the views and columns checked at startup.
- Access groups (`storage_root_access_profiles`): one AD group per storage root and level (READ/WRITE), created on the first approved request for that level, then reused (only members are added). No `access_profiles` catalog, no zone-level templates.
- Directory snapshots: only the active one and the previous archived one keep their user/group/membership rows (`DirectorySnapshotsRepo.purge_archived_details`).

Containers:
- One `Containerfile` per service. auth-service, core-service and capsule-runner (and fives-scanner) are built from the root of the repository, filtered by the root `.containerignore` (an allow-list: a new file they copy must be added there); the others from their own directory, with their own `.containerignore`. Python services (capsule-runner included) share the same template: `python:3.14-slim-trixie`, no venv, code owned by root, non-root user `app` with one UID per service (auth 10001, core 10002, capsule 10003, wizard 10005, frontend 10006). The frontend uses `node:26-alpine`.
- Dependencies are pinned (`==` in `requirements.txt`, lockfile for npm); a library shared by several services has the same version everywhere.
- Every service has a compose healthcheck and services start once their dependencies are healthy. `/health` checks what the service needs and answers 503 otherwise: database + Valkey (core), Valkey (auth), Valkey + Dramatiq processes (worker, `python -m app.healthcheck`, HTTPS or HTTP like `start.sh`); frontend `/login`.
- Python lint: `make lint` (Ruff, `ruff.toml`); it must pass before a commit.
- One root `podman-compose.yml` (all services, shared hardening via `x-hardening`) and one root `.env` (model: `.env.example`). Each service lists only the variables it reads in `environment:` — no `env_file`, so secrets are not spread to every container. Topology URLs are code defaults in the Python services; the frontend gets `B2S_AUTH_URL` / `B2S_CORE_URL` as fixed values in the compose file.
- `make up` / `make down` / `make logs` / `make logs-<service>`; the database wizard runs on demand (`make wizard`, profile `wizard`).
- Product images are built only by `scripts/images.sh` (make deploy, make wizard, make up, the web interface outside its container, the offline kit, the install lab): a new service or build context goes there, never into another `podman build` or `podman-compose build`.

Offline installation (`packaging/`, `docs/hors-ligne.md`):
- Nothing may be downloaded at install or deploy time when the offline kit is there (`offline/`: wheels, web, node): Python environments go through `pip_install` (`scripts/lib.sh`, `--no-index` with the kit), images are never built when `B2S_PREBUILT_IMAGES=1`.
- A new Python dependency must have a wheel or build for Python 3.14 on EL 9 (the kit is built for it); a new system tool needed at runtime goes to the `Requires` of `packaging/rpm/borntoshare.spec` or to the packages of `packaging/offline/install.sh`.
- The RPM is read-only (`/usr/share/borntoshare`); state lives in the installation directory of `b2s-ctl init`, never touched by an upgrade.

## Checks

Run before pushing (CI runs the same in `.github/workflows/ci.yml`):
- Python services: `python -m pytest -q` in each service directory (`wizard-ui/backend` for the wizard; auth-service needs `INTERNAL_TOKEN` set).
- Frontend (`frontend-service`): `npm run build`, the `npm run test:*` scripts, and `npm run check` (must report 0 errors, enforced by CI).

## Credit-saving behavior

When possible:
- Read only the files needed for the task.
- Avoid broad repository searches.
- Avoid rewriting full files.
- Avoid verbose summaries.
- Prefer one small patch at a time.
- Ask for confirmation before large multi-service changes.