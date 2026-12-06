# CLAUDE.md — BornToShare

## 1. Project identity

BornToShare is a Windows file-share governance application.

Repository: `RaphPrch/borntoshare`
Primary branch: `main`

This is an existing V1 application entering a stabilization and quality-improvement phase.

**Priority: preserve, stabilize and improve existing functionality. Do not rebuild the application.**

## 2. Mandatory working principles

- Work on the existing implementation.
- Understand the relevant code before changing it.
- Prefer the smallest possible change.
- Respect existing architecture and conventions.
- Do not introduce unnecessary abstractions, services or dependencies.
- Do not duplicate existing functionality.
- Do not rename APIs, routes, components or database objects without justification.
- Never remove working functionality as part of an unrelated task.
- Do not perform unsolicited refactoring.
- Never assume a component is obsolete without checking its references.
- Do not invent implementation details when the code does not establish them.

## 3. Architecture — Source of truth

### Frontend
`frontend-service/`

- SvelteKit 5
- Node.js 26
- Server-side rendering
- Backend For Frontend (BFF)
- Single public application entry point.

The browser communicates exclusively through relative `/api/*` routes.

The BFF routes requests to:
- `auth-service`
- `core-service`
- Licensed 5S module when installed.

Never expose internal service URLs or internal endpoints to browser code.

### Authentication
`auth-service/`

- FastAPI / Python 3.14
- Local authentication
- Active Directory authentication through LDAP/LDAPS
- Optional Keycloak OIDC
- Redis-backed sessions
- Signed principal cookie.

Authentication and session management belong here.

User identities, roles and application data are obtained from core-service.

### Application core
`core-service/`

- FastAPI / Python 3.14
- SQLAlchemy 2.x
- MariaDB
- Redis / Dramatiq
- Governance and business logic
- API and internal API
- Audit and logging
- Scheduling and job orchestration
- Secrets management
- Storage and identity management.

**There is no standalone DAL service.**

The data access layer is integrated into core-service:

- `app/data/models/`: ORM models.
- `app/data/repositories/`: database access and queries.
- `app/services/`: business logic.
- `app/api/`: HTTP endpoints.
- `app/api/governance/`: governance orchestration.
- `app/jobs/`: asynchronous jobs and scheduling.
- `app/core/`: configuration, database, security and shared infrastructure.

Respect these boundaries.

Only the appropriate data and service layers should access the database. Governance orchestration must not bypass the established architecture.

### Worker
`capsule-runner/`

- Python 3.14
- FastAPI agent API
- Dramatiq worker
- Redis broker
- LDAP/LDAPS
- Kerberos
- SMB3
- NTFS ACLs
- DFS
- WinRM / PSRP.

The worker executes operations on Active Directory and Windows file servers.

Core-service orchestrates operations; capsule-runner executes them.

The worker is agentless on target servers.

Never move LDAP, SMB or Windows server operations into core-service.

### Installation
`wizard-ui/`

- FastAPI
- Python 3.14
- Initial database creation
- SQL account creation
- Initial administrator
- License and module initialization.

The wizard is an installation tool, not a permanent application service.

Database updates are handled by `scripts/deploy.sh`.

### Infrastructure

- Podman and podman-compose.
- Root `podman-compose.yml`.
- Optional hybrid and native deployment.
- Redis for sessions and asynchronous jobs.
- MariaDB for application data and audit logs.
- Podman secrets for passwords and encryption keys.

Do not introduce Docker-specific deployment assumptions or a new orchestration platform.

## 4. Database rules

Current application database: MariaDB.

Do not assume PostgreSQL is already implemented.

There is no Alembic migration system.

SQL is maintained in:

`wizard-ui/backend/app/sql/`

Main SQL directories:
- `schema/`
- `views/`
- `indexes/`
- `logging/`

Rules:

- Runtime services do not modify the database schema.
- Schema modifications use SQL packs.
- SQL packs must be idempotent.
- Deployments replay configured SQL packs.
- Update `scripts/deploy.sh` when a new pack must be deployed.
- Respect the schema contracts checked by `core-service/app/core/db.py`.
- Never recreate or replace existing database structures without understanding their dependencies.
- Do not create unused tables, indexes or views.

Database accounts follow least privilege.

## 5. 5S module boundaries

The 5S engine is maintained in a separate private repository.

Its implementation is not part of this public repository.

The public repository contains:
- 5S frontend screens.
- Core integration endpoints.
- Deployment integration.
- License and feature management.
- Installation references.

Never recreate the 5S engine in this repository.

Never create replacement implementations for private module components.

Preserve the integration contracts.

## 6. Frontend and UX conventions

Before creating a component, search for an existing reusable implementation.

Important references:

- `frontend-service/docs/structure.md`
- `frontend-service/docs/ui-conventions.md`
- `Agents.md`

Rules:

- Reuse existing shared components.
- Reuse CSS tokens and existing design system.
- Keep the current BornToShare visual identity.
- Avoid duplicate CSS and duplicate components.
- No new UI framework without explicit approval.
- No unnecessary animations or visual effects.
- Keep the interface compact, consistent and professional.
- All visible text must use the existing i18n system.
- Support French and English.
- Preserve existing navigation conventions.
- Report UI failures through existing error handling.

Do not change the global theme unless explicitly requested.

## 7. Security requirements

Security is a core application requirement.

- Never expose internal APIs.
- Preserve internal service authentication.
- Preserve existing authorization checks.
- Preserve guardian and administrator boundaries.
- Never bypass storage-root authorization.
- Keep service accounts at minimum privilege.
- Never expose passwords, tokens or secrets in logs.
- Never put passwords in command-line arguments.
- Preserve the existing secret-file mechanism.
- Do not weaken TLS or authentication validation.
- Do not introduce NTLM or CredSSP into the Kerberos-only WinRM implementation.
- Preserve worker scope restrictions.

Any security-related change must include appropriate validation.

## 8. Worker and job contracts

A worker action can involve several synchronized components.

Before changing an action, inspect:

- `capsule-runner/app/core/action_registry.py`
- `capsule-runner/app/core/scope_guard.py`
- `capsule-runner/app/shared/b2s_job_contracts/`
- `core-service/app/jobs/b2s_job_contracts/`
- Relevant core services and tests.

Preserve queue names, payload contracts, authorization scope and result handling.

Never change one side of a worker contract without checking the other side.

## 9. Token and context optimization

This section is mandatory.

### Repository exploration

- Never read the entire repository by default.
- Never launch a global audit for a localized task.
- Start with the requested feature or error.
- Inspect the directly related implementation.
- Follow imports and dependencies only when necessary.
- Use targeted searches.
- Do not reread files already understood in the current session.
- Avoid dumping entire files into the context.
- Prefer relevant excerpts and targeted diffs.

### Implementation

- Avoid unnecessary agents and parallel exploration.
- Do not use agents for simple modifications.
- Do not generate multiple alternative implementations unless requested.
- Do not rewrite entire files when a small patch is sufficient.
- Do not generate unnecessary documentation.
- Do not repeat information already established in the session.

### Context management

- For independent tasks, start a fresh session.
- Use context compaction when a session becomes large.
- Keep task-specific information in the task instructions.
- Do not retain unrelated investigations in the active context.

### Output

- Keep explanations short.
- Show only relevant technical details.
- Avoid verbose progress reports.
- Summarize modified files and tests.

## 10. Required development workflow

For every task:

1. Understand the requested objective.
2. Identify the relevant files.
3. Check existing implementation and dependencies.
4. State a short plan if more than three files or multiple services are involved.
5. Modify only the necessary files.
6. Check for regressions.
7. Execute relevant tests.
8. Review the final diff.

Never perform a global refactoring as part of a localized fix.

If the requested change requires an architectural modification, explain why before implementing it.

## 11. Testing

Use existing project tests first.

Python:
- Run targeted pytest tests in the relevant service.
- Run Ruff for modified Python code.
- Respect the Python 3.14 environment.

Frontend:
- Run relevant `npm run test:*` scripts.
- Run `npm run check`.
- Run `npm run build` for significant frontend changes.

Integration:
- Validate API contracts between services.
- Validate worker action wiring when applicable.
- Validate database compatibility when SQL changes are involved.

Do not claim tests passed unless they were actually executed.

## 12. Stabilization priority

BornToShare is an existing V1.

Prioritize:

1. Functional correctness.
2. Security and authorization.
3. Error handling.
4. Logging and traceability.
5. Database consistency.
6. Performance.
7. UX consistency.
8. Maintainability.

Avoid introducing ambitious new architecture or unnecessary technologies during stabilization.

Do not build a replacement for an existing external product without explicit approval.

## 13. Final response format

At the end of each task, provide:

- What changed.
- Files modified.
- Tests executed and results.
- Remaining issues, if any.

Be concise and factual.

**Golden rule: make BornToShare more reliable without making it unnecessarily more complex.**