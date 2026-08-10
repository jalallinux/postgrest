## Why

The database schema is currently defined by `initdb/*.sql`, mounted at `/docker-entrypoint-initdb.d`. PostgreSQL runs that directory **exactly once**, on an empty data volume. Every schema change after the first startup therefore requires `make clean` — destroying the entire database — or an out-of-band manual `psql` session that nobody records. There is no schema version, no record of what has been applied, and no way to tell whether two developers' databases are the same. That is acceptable for a spike and untenable for a project that now has roles, RLS policies, and an auth system to evolve.

Flyway makes the schema an ordered, versioned, replayable chain of SQL files that can be applied incrementally to a live database, so schema evolution stops being coupled to volume deletion.

## What Changes

- **BREAKING (developer environments)**: `initdb/` is deleted and the `/docker-entrypoint-initdb.d` mount is removed from `docker-compose.yml`. Every developer performs a **one-time `make clean && make up`**. Existing dev volumes are disposable; no baseline path is supported. `baselineOnMigrate` is **not** enabled.
- Add `migrations/` as the single source of truth for all database structure: schemas, extensions, roles, tables, indexes, constraints, functions, triggers, GRANTs, and RLS policies.
- Add a one-shot `migrate` Compose service (pinned `flyway/flyway` image) that runs `flyway migrate` against the healthy `db` before any application service starts.
- Add a one-shot `db-secrets` Compose service that injects environment-specific secrets — the `authenticator` role password and the JWT signing secret — into the database *after* migrations. **No secret ever appears in a committed migration file.**
- Extend the Makefile: `make up` becomes `stop postgrest + swagger → db → healthy → migrate → db-secrets → swagger-docs → start postgrest + swagger`, aborting immediately if any preparation step fails. New targets: `migrate`, `migration-info`, `migration-validate`, `secrets`.
- PostgREST **must not serve traffic** against a database whose migration sequence failed. `make up` therefore stops the API *before* migrating, so a failure on an already-running stack takes the API down rather than leaving it live against a half-migrated database.
- **Secret hygiene**: `.env` is currently tracked by Git with live credentials. This change adds `.gitignore`, untracks `.env`, adds a placeholder-only `.env.example`, and documents that previously committed credentials must be regenerated.
- Unchanged: the PostgREST runtime privilege model (still connects as `authenticator`), the role hierarchy, the auth RPC surface (`/rpc/signup`, `/rpc/login`), bcrypt password hashing, HS256 JWT generation, all RLS policies, and `docs/swagger-description.md` as the editable Swagger description source.

### Why not just keep `initdb/`

`docker-entrypoint-initdb.d` is an *initialization* hook, not a migration system. It has no version table, no checksums, no notion of "pending", no failure state that survives the container, and it is skipped entirely whenever `PGDATA` is non-empty. Making the scripts idempotent (`IF NOT EXISTS` everywhere) does not fix this — it hides drift instead of detecting it.

### Security implications

- **Migration identity ≠ PostgREST runtime identity.** Flyway connects with the superuser-equivalent `${POSTGRES_USER}` because it performs `CREATE ROLE` and `ALTER DEFAULT PRIVILEGES`. PostgREST continues to connect as the least-privileged `authenticator` (LOGIN NOINHERIT, no direct table access). This change must not blur that line.
- Secrets move *out* of SQL that could be committed: role passwords and the JWT secret are applied by `db-secrets` from `.env`, and rotation becomes `edit .env && make secrets` rather than a new migration.
- `.env` stops being tracked by Git, and the credentials it has been carrying in version control are regenerated. Untracking does not remove them from history; regenerating them is what makes the exposure moot.
- Existing security posture (`REVOKE ALL FROM PUBLIC`, restrictive `ALTER DEFAULT PRIVILEGES`, `FORCE ROW LEVEL SECURITY` on `public.todos`) is carried over verbatim and verified by explicit cross-user tests.
- Storing the JWT signing secret in `auth.jwt_config` is preserved as-is. Reviewing that design is out of scope and recorded as a follow-up.

## Capabilities

### New Capabilities
- `database-migrations`: Versioned, forward-only Flyway schema evolution — migration authoring rules, ordering, checksum/validation behavior, fresh-database guarantees, and failure semantics.
- `environment-secrets`: Post-migration injection and rotation of environment-specific secrets (authenticator password, JWT signing secret) without touching versioned SQL.
- `stack-orchestration`: Ordered, fail-fast startup of the Compose stack, and the one-shot vs. long-running service contract.

### Modified Capabilities
<!-- None. openspec/specs/ contains no existing capability specs; the auth, RLS,
     and Swagger behaviors are preserved byte-for-behavior by this change and gain
     no new requirements. -->

## Impact

| Area | Impact |
| --- | --- |
| `initdb/01-init.sql`, `02-auth.sql`, `03-todos.sql` | Deleted; content redistributed into `migrations/` and `db-secrets` |
| `migrations/` | New directory, versioned SQL, mounted read-only into Flyway |
| `docker-compose.yml` | `initdb` mount removed; `migrate` and `db-secrets` one-shot services added; `swagger` loses its implicit `swagger-docs` dependency |
| `Makefile` | `up` gains migrate + secrets steps; four new targets |
| `.env` | New: `FLYWAY_VERSION=13.2.0-alpine`. Existing vars reused for the migration connection; no secret duplication. **Untracked from Git**; replaced in version control by a placeholder-only `.env.example` |
| `.gitignore` | New file, ignoring `.env` |
| `openspec/config.yaml` | Project context updated: `initdb/` conventions replaced by migration authoring rules |
| Developer workflow | One-time volume reset; thereafter schema changes are additive files, no data loss |
| CI / fresh environments | Schema built **exclusively** by replaying the full migration chain |
| PostgREST / Swagger UI runtime | No change to images, ports, connection identity, or exposed API surface |

### Non-goals

- No ORM, no application server, no migration framework other than Flyway.
- No change to the PostgREST runtime role, JWT algorithm, claim shape, or auth RPC signatures.
- No weakening of RLS, GRANTs, or default privileges.
- No rewrite of CRUD endpoints into RPC.
- No Flyway Undo / rollback scripts — the strategy is forward-fix.
- No production deployment pipeline; production guidance is documented, not implemented.
- No review of whether the JWT secret belongs in `auth.jwt_config` (follow-up).
