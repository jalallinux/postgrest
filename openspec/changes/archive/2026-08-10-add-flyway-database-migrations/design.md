## Context

See `proposal.md — Why` for motivation. This section records only the current-state facts that constrain the design.

### Current architecture

```mermaid
flowchart LR
    C[Client / Swagger UI] --> P[PostgREST :4000]
    P -->|authenticator| DB[(PostgreSQL 18)]
    S[Swagger UI :8080] --> P
    SD[swagger-docs one-shot] -->|COMMENT ON SCHEMA public| DB
    ID[initdb/*.sql] -.->|only on empty PGDATA| DB
```

### Current initialization lifecycle

`docker-compose.yml` mounts `./initdb` at `/docker-entrypoint-initdb.d:ro`. The `postgres` entrypoint executes that directory **only when `PGDATA` is empty**, as `${POSTGRES_USER}`, via `psql` — which is why the scripts can use psql meta-commands (`\getenv`, `\gexec`, `\if`). The volume is `postgres_data:/var/lib/postgresql`.

| Script | Objects created |
| --- | --- |
| `01-init.sql` | Reads `POSTGREST_AUTHENTICATOR_PASSWORD` via `\getenv`; creates roles `authenticator` (LOGIN NOINHERIT, password inlined via `format()` + `\gexec`), `anon`, `app_user`, `app_admin` (all NOLOGIN); `GRANT anon/app_user/app_admin TO authenticator`; `REVOKE ALL ON SCHEMA public FROM PUBLIC`; `GRANT USAGE ON SCHEMA public` to the three API roles; blanket table/sequence GRANT+REVOKE; `ALTER DEFAULT PRIVILEGES` for tables, sequences, functions; functions `public.current_user_id()` and `public.current_jwt_role()` plus their GRANTs |
| `02-auth.sql` | Reads `PGRST_JWT_SECRET` via `\getenv`; schema `extensions`; `pgcrypto` in `extensions`; schema `auth`; `auth.users`; unique index `users_email_lower_unique`; `auth.jwt_config` **and the INSERT of the live secret**; functions `auth.base64url`, `auth.sign_jwt` (SECURITY DEFINER), `auth.create_access_token` (SECURITY DEFINER), `public.signup`, `public.login` (both SECURITY DEFINER); `GRANT EXECUTE ... TO anon`; `ALTER DEFAULT PRIVILEGES IN SCHEMA auth`; `NOTIFY pgrst` |
| `03-todos.sql` | `public.todos`; FK `todos_user_id_fkey → auth.users(id) ON DELETE CASCADE` (guarded by a `DO` block); indexes `todos_user_id_idx`, `todos_user_completed_idx`; function `public.set_updated_at()`; trigger `todos_set_updated_at`; GRANTs to `app_user`/`app_admin`; `ENABLE` + `FORCE ROW LEVEL SECURITY`; policies `todos_select_own`, `todos_insert_own`, `todos_update_own`, `todos_delete_own`, `todos_admin_all`; `NOTIFY pgrst` |

Hard ordering constraints extracted from the above:

```mermaid
flowchart TD
    R[roles: authenticator, anon, app_user, app_admin] --> G[schema grants + default privileges]
    R --> AU[auth schema + auth.users]
    EX[extensions schema + pgcrypto] --> AU
    EX --> JF[auth.sign_jwt / create_access_token]
    AU --> JF
    JC[auth.jwt_config] --> JF
    JF --> RPC[public.signup / public.login]
    CU["public.current_user_id()"] --> TD[public.todos default + RLS policies]
    AU --> TD
    EX --> TD
    G --> TD
```

`public.current_user_id()` is required by `public.todos` both as a column DEFAULT and inside every `app_user` policy — it must exist before the table. `extensions.gen_random_uuid()` is required as a DEFAULT by both `auth.users` and `public.todos`.

### Constraints that shape the design

- **psql meta-commands are unavailable to Flyway.** `\getenv`, `\gexec`, `\if` are `psql` client features. Flyway executes SQL over JDBC. Every construct that relies on them must be re-expressed as plain SQL or moved out of migrations.
- **`CREATE ROLE` is cluster-scoped**, not database-scoped, while `flyway_schema_history` lives in one database. History and role state can disagree if the cluster is shared.
- **The `authenticator` password and `PGRST_JWT_SECRET` are values, not structure**, and per the proposal must never be committed.
- The stack has an established one-shot pattern (`swagger-docs`: a `postgres` image running `psql` with `ON_ERROR_STOP=1`) worth reusing rather than inventing a second mechanism.

## Goals / Non-Goals

**Goals**

- One replayable chain that builds the full schema from empty, with no initialization hook in the loop.
- Clear ownership split: `migrations/` = structure, `db-secrets` = values, `swagger-docs` = prose.
- Startup that refuses to serve traffic on a database whose preparation failed.
- Preserve the runtime privilege model, the auth surface, and every RLS policy byte-for-behavior.

**Non-Goals (design level)**

- No Flyway `undo`, no repeatable (`R__`) migrations in the first cut — introduced only if a real need appears.
- No Flyway Teams/Enterprise features (`cherryPick`, `dryRun`, drift detection); Community only.
- No `flyway.toml`; configuration stays in Compose environment variables so `.env` remains the single config surface.
- No production deployment automation. Production guidance is documented, not built.

## Decisions

### D1 — Flyway image: `flyway/flyway:13.2.0-alpine`, pinned

**Chosen and fixed:** `flyway/flyway:13.2.0-alpine`, recorded as `FLYWAY_VERSION=13.2.0-alpine`. This is a decided value, not a suggestion.

**Why:** `flyway/flyway` is the Apache-2.0 open-source distribution; `redgate/flyway` is the commercial packaging and pulls in edition/licensing surface this project has no use for. Both publish identical version tags. Pinning to a full `MAJOR.MINOR.PATCH` is non-negotiable — `latest` means an image refresh can change checksum computation, validation strictness, or default behavior between two developers' machines and produce a spurious "migration checksum mismatch" that has nothing to do with the SQL. The version is exposed as `FLYWAY_VERSION` in `.env` so bumping it is a reviewable one-line diff.

**Note on `.env`:** `POSTGREST_VERSION=latest` and `SWAGGER_VERSION=latest` are pre-existing and out of scope here, but the same argument applies to them — recorded as a follow-up, not changed by this task.

**Alternative rejected:** running `flyway` from a custom Dockerfile. More to maintain, no benefit.

**Implementation verifies, it does not re-decide.** The implementation task confirms that `13.2.0-alpine` pulls, that its bundled PostgreSQL JDBC driver connects to this PostgreSQL 18 instance, and that `flyway info` succeeds. If any of those checks fails, that is a **blocker to raise**, not a licence to substitute a different tag. Implementation must not silently upgrade or downgrade Flyway. Any future version change is an explicit, separately reviewed change: bump `FLYWAY_VERSION` → `make migration-validate` → `make clean && make up`. `latest` is never used.

### D2 — Flyway configured entirely by environment variables

```yaml
migrate:
  image: flyway/flyway:${FLYWAY_VERSION}
  profiles: ["tools"]
  environment:
    FLYWAY_URL: "jdbc:postgresql://db:5432/${POSTGRES_DB}"
    FLYWAY_USER: ${POSTGRES_USER}
    FLYWAY_PASSWORD: ${POSTGRES_PASSWORD}
    FLYWAY_LOCATIONS: filesystem:/flyway/sql
    FLYWAY_CONNECT_RETRIES: "10"
    FLYWAY_BASELINE_ON_MIGRATE: "false"
    FLYWAY_VALIDATE_ON_MIGRATE: "true"
    FLYWAY_CLEAN_DISABLED: "true"
  command: ["migrate"]
  volumes:
    - ./migrations:/flyway/sql:ro
  depends_on:
    db:
      condition: service_healthy
```

**Why explicit `FLYWAY_LOCATIONS`:** Flyway 10 removed the default SQL folder from the CLI/Docker images. Relying on an implicit path is exactly the kind of silent-nothing-to-do failure this change exists to eliminate. `filesystem:/flyway/sql` with a matching read-only mount is explicit and version-proof.

**Why `cleanDisabled=true`:** `flyway clean` drops every object in the target schemas. It has no legitimate use in this workflow, and the destructive path is already covered by `make clean` at the volume level. Disabling it removes a foot-gun entirely.

**Why `validateOnMigrate=true` (the default, stated explicitly):** it is the mechanism that enforces the "applied migrations are immutable" requirement. Stating it in the compose file makes the guarantee visible rather than inherited.

**Why `profiles: ["tools"]`:** see D9.

### D3 — Migration identity is `${POSTGRES_USER}`; runtime identity stays `authenticator`

```mermaid
flowchart LR
    F[Flyway one-shot] -->|"POSTGRES_USER — DDL, CREATE ROLE, ALTER DEFAULT PRIVILEGES"| DB[(PostgreSQL)]
    SEC[db-secrets one-shot] -->|"POSTGRES_USER — ALTER ROLE, UPSERT secret"| DB
    P[PostgREST long-running] -->|"authenticator — LOGIN NOINHERIT, no table privileges"| DB
    P -.->|SET LOCAL ROLE per JWT| A[anon]
    P -.-> U[app_user]
    P -.-> AD[app_admin]
```

**Migration identity ≠ PostgREST runtime identity.** These are separate concerns and must stay separate.

Flyway needs `CREATE ROLE` (superuser or `CREATEROLE`) and must be the owner that `ALTER DEFAULT PRIVILEGES` binds to. In this repo `${POSTGRES_USER}` is `postgres` — the bootstrap superuser — which is acceptable **for local development**: it is the same identity that runs `initdb` today, so the change introduces no new privilege.

**Production recommendation (documented, not implemented here):** create a dedicated `flyway_migrator` role with `CREATEROLE` and ownership of the application schemas, and give it credentials distinct from both the bootstrap superuser and `authenticator`. A superuser migration identity in production means a compromised CI runner owns the cluster. Because `ALTER DEFAULT PRIVILEGES` is per-grantor, switching the migration identity later is not free — it is called out as a follow-up so the decision is deliberate rather than discovered.

Nothing in this change touches `PGRST_DB_URI`. PostgREST keeps connecting as `authenticator`.

### D4 — Migration layout and naming

```text
migrations/
├── V001__roles_and_privileges.sql
├── V002__extensions_and_auth_schema.sql
├── V003__auth_functions_and_rpc.sql
└── V004__todos.sql
```

`V<NNN>__<snake_case_description>.sql`, three-digit zero-padded, monotonic, one concern per file.

**Why four files rather than mirroring the three initdb scripts:** `02-auth.sql` currently mixes two distinct concerns — the storage layer (`extensions`, `auth` schema, `auth.users`, `auth.jwt_config`) and the behavior layer (JWT signing, `signup`, `login`). Splitting them puts the boundary where the dependency graph already has one and keeps each file small enough to review. This is a file-boundary change only; the SQL is carried over as-is.

**Why `V001` and not `V1`:** zero-padding keeps lexical and numeric order identical in directory listings, which matters once the chain passes ten files.

**Rejected — timestamp versions (`V20260810120000__`):** they solve concurrent-branch version collisions, a problem a single-developer project does not have, at the cost of unreadable ordering.

**Rules, restated for authors** (normative form lives in `specs/database-migrations/spec.md`):

- Never edit an applied migration. Fix forward with a new version.
- Never reuse a version number.
- No `IF NOT EXISTS` / `CREATE OR REPLACE` used as a shield against unknown state. Permitted only where conditional intent is real: `CREATE EXTENSION IF NOT EXISTS pgcrypto` (the extension may legitimately pre-exist in a base image) and `CREATE OR REPLACE FUNCTION` when a later migration deliberately redefines a body.
- Bare `CREATE TABLE`, `CREATE INDEX`, `CREATE POLICY`, `ALTER TABLE ... ADD CONSTRAINT`. If one of those fails because the object exists, the database is not in the state the chain says it is — surface it.

This is a real change of behavior from the current scripts, which are guarded throughout because `initdb` conventions demanded idempotence. Under Flyway, "already applied" is tracked by `flyway_schema_history`, so idempotence at the statement level is not just unnecessary, it is actively harmful — it converts drift into silence.

### D5 — `CREATE ROLE` inside `V001`, password excluded

Roles are created by Flyway in `V001` — they are structural, the rest of the chain depends on them, and putting them anywhere else reintroduces a second SQL entry point.

The `\gexec` trick in `01-init.sql` disappears. `authenticator` is created **without any password**:

```sql
CREATE ROLE authenticator LOGIN NOINHERIT;
```

A LOGIN role with no password cannot authenticate under `scram-sha-256`, so the database is not usable by PostgREST until `db-secrets` runs — which is the desired ordering and a fail-closed default.

**Cluster-scope caveat:** roles are cluster-wide but `flyway_schema_history` is per-database. If someone points a second database in the same cluster at this chain, `V001` fails on the pre-existing roles. That is the correct outcome (see D4) and is documented in the troubleshooting section; the supported topology is one application database per cluster.

**Rejected — `DO $$ ... IF NOT EXISTS ... $$` around role creation:** it makes `V001` succeed against a cluster whose roles were created by something else, with unknown attributes. That is precisely the silent-drift-acceptance this change is meant to end.

**Rejected — Flyway placeholders for the password (`FLYWAY_PLACEHOLDERS_*`):** the substituted value participates in the checksum only as the raw file text, so rotating the password would not re-run anything — and any migration-time password write is a rotation mechanism that cannot rotate.

### D6 — `db-secrets`: one-shot, idempotent, independently runnable

Same shape as the existing `swagger-docs` service — a `postgres` image running `psql` with `ON_ERROR_STOP=1` — so the stack has one one-shot idiom, not two.

Responsibilities, in order:

1. Fail immediately if `POSTGREST_AUTHENTICATOR_PASSWORD` or `PGRST_JWT_SECRET` is unset or empty.
2. `ALTER ROLE authenticator PASSWORD :'password'` — idempotent by nature; also the rotation path.
3. `INSERT INTO auth.jwt_config (id, secret) VALUES (true, :'secret') ON CONFLICT (id) DO UPDATE SET secret = EXCLUDED.secret` — carried over verbatim from `02-auth.sql`.
4. `NOTIFY pgrst, 'reload schema'`.

Secrets reach the container as environment variables and enter SQL through `psql`'s `--set` + `:'var'` quoting — never string-interpolated into SQL text.

**Why not a Flyway repeatable migration (`R__secrets.sql`):** a repeatable migration re-runs on checksum change. The checksum is over file text, which would not contain the secret. It would run once and never again — the opposite of a rotation mechanism.

**Rotation procedure:** edit `.env` → `make secrets` → restart PostgREST if the changed value is one PostgREST itself holds (`PGRST_JWT_SECRET`, `POSTGREST_AUTHENTICATOR_PASSWORD` — both appear in PostgREST's own environment, so both require a restart to take effect on that side).

### D7 — Startup orchestration: stop the API *first*, then prepare, then start

**The gap this closes.** "Abort before starting PostgREST" is not sufficient on a stack that is already up. If `postgrest` and `swagger` are running from a previous session and a newly added migration fails, a recipe that merely aborts leaves the *old* PostgREST process serving traffic against a database whose migration sequence did not complete. Nothing started it — but nothing stopped it either, and the operator sees a failed `make up` alongside a live, apparently-healthy API on a half-migrated database. The requirement is that PostgREST must not **serve traffic** on such a database, not merely that it must not be **launched**.

So `make up` stops the runtime services before touching the database.

```mermaid
flowchart TD
    M[make up] --> ST["docker compose stop postgrest swagger — API goes dark first"]
    ST --> DB[docker compose up -d db]
    DB --> H{healthcheck reports healthy?}
    H -->|no| W[wait 1s] --> H
    H -->|yes| F["docker compose run --rm migrate"]
    F --> S{exit 0?}
    S -->|no| X["abort: non-zero exit — API stays stopped"]
    S -->|yes| SEC["docker compose run --rm db-secrets"]
    SEC --> S2{exit 0?}
    S2 -->|no| X
    S2 -->|yes| D["docker compose run --rm swagger-docs"]
    D --> S3{exit 0?}
    S3 -->|no| X
    S3 -->|yes| P[docker compose up -d postgrest swagger]
```

Shape of the recipe:

```makefile
up:
	@docker compose stop postgrest swagger >/dev/null 2>&1 || true
	@docker compose up -d db
	# poll .State.Health.Status until healthy
	@docker compose run --rm migrate
	@docker compose run --rm db-secrets
	@docker compose run --rm swagger-docs
	@docker compose up -d postgrest swagger
```

**Where `|| true` is and is not allowed.** Exactly one place: the leading `stop`, because the services legitimately may not exist yet on a first run and a "no such service" there is not a failure. Every other step propagates its status. `migrate`, `db-secrets`, and `swagger-docs` must never be followed by `|| true`, `; true`, or any construct that discards a non-zero exit.

**Fail-fast mechanics.** Make aborts a target at the first non-zero recipe line, so no `set -e` is needed — the entire requirement is to not swallow the status. The current recipe pipes steps to `>/dev/null`, which preserves exit status but discards the diagnostic; the three preparation steps keep stderr on the terminal, because a failed migration must print *which* migration failed. Only the leading `stop` suppresses output.

**Consequence, stated plainly:** a failed `make up` leaves the database running and the API down. That is the correct end state — the operator fixes the migration and re-runs `make up`, which brings the API back. `make restart` (`down` then `up`) inherits this behavior for free.

**Not covered by this design:** an operator who manually runs `docker compose up -d postgrest` against a half-migrated database. Compose has no mechanism to prevent that; `make up` is the supported entry point.

### D8 — Transaction behavior and failure semantics

PostgreSQL supports transactional DDL, and Flyway wraps each versioned migration in a transaction on PostgreSQL. A migration that fails part-way rolls back entirely and is not recorded as applied; the run exits non-zero; earlier migrations in the same run stay applied.

Flyway PostgreSQL migrations stay transactional by default, and every statement in this chain — `CREATE ROLE`, `CREATE SCHEMA`, `CREATE EXTENSION`, `ALTER DEFAULT PRIVILEGES`, `CREATE TABLE`, `CREATE POLICY` — runs inside a transaction. No migration here needs to opt out.

If a future migration contains an operation that genuinely cannot execute inside a transaction — `CREATE INDEX CONCURRENTLY` is the canonical example — that migration must be isolated in its own file and explicitly structured as non-transactional, and kept minimal, because a failure inside it leaves partial state requiring manual repair.

`ALTER TYPE ... ADD VALUE` is *not* such an operation on modern PostgreSQL: it is supported inside a transaction, with the caveat that the newly added enum value cannot be used until that transaction commits. A migration that adds an enum value and then uses it must therefore split across two migrations, not opt out of transactions.

This design deliberately does not carry a list of "non-transactional PostgreSQL statements." Such lists go stale as PostgreSQL relaxes restrictions version by version, and a stale list drives the wrong decision. The rule is the general one above: isolate and mark a migration non-transactional only when an operation in it actually cannot run in a transaction on the PostgreSQL version in use.

**Recovery from a failed migration:** Flyway records the failure. Because PostgreSQL rolled the statements back, the standard recovery is to fix the SQL in the *unapplied* file and re-run — no `flyway repair` needed. `repair` is reserved for the case where the history table itself is inconsistent, and is documented as a manual escape hatch, not a Makefile target (a target invites reaching for it reflexively, and `repair` rewrites checksums, which can paper over a real edit-after-apply).

### D9 — Compose service classification

| Service | Kind | How it runs | Notes |
| --- | --- | --- | --- |
| `db` | long-running | `up -d` | unchanged except the removed `initdb` mount |
| `postgrest` | long-running | `up -d` | unchanged; still `authenticator` |
| `swagger` | long-running | `up -d` | `depends_on: swagger-docs` **removed** (see below) |
| `migrate` | one-shot | `run --rm` | new |
| `db-secrets` | one-shot | `run --rm` | new |
| `swagger-docs` | one-shot | `run --rm` | existing |

All three one-shot services get `profiles: ["tools"]`. A service with a profile is not started by a bare `docker compose up`, but `docker compose run --rm <svc>` starts it regardless — exactly the semantics needed.

**A real bug this fixes:** `swagger` currently declares `depends_on: [postgrest, swagger-docs]`. That makes a plain `docker compose up` start `swagger-docs` as a dependency, on top of the `run --rm` invocation the Makefile already performs — the documentation sync runs twice, and a bare `up` bypasses migrations entirely while still appearing to work. Dropping that dependency edge and adding the profile closes both holes.

### D10 — Swagger documentation stays out of migrations

`docs/swagger-description.md` remains the editable source of truth, applied by `swagger-docs` as `COMMENT ON SCHEMA public`. It is prose that changes on a different cadence than schema and carries no structural meaning.

Putting it in a migration would mean every typo fix is a new immutable versioned file, and the description would be frozen at whatever the last migration said — with the current `COMMENT ON SCHEMA` approach a migration would also silently clobber it. Keeping it in a one-shot preserves `make docs` as a sub-second operation.

**Interaction to be aware of:** `COMMENT ON SCHEMA public` is schema state. If a future migration sets a comment on `public`, it and `swagger-docs` will fight. Rule: **no migration touches the comment on schema `public`.** Recorded in the migration authoring rules.

### D11 — Adoption: clean reset, no baseline

Per the decision recorded in the proposal: `baselineOnMigrate` stays `false`, no baseline version is configured, and every developer performs a one-time `make clean && make up`.

```mermaid
flowchart LR
    subgraph "Case A — fresh (the only supported path)"
      A1[empty volume] --> A2[V001] --> A3[V002] --> A4[V003] --> A5[V004] --> A6[db-secrets]
    end
    subgraph "Case B — legacy volume"
      B1[objects exist, no history] --> B2[V001 fails: role already exists]
      B2 --> B3["make clean && make up"] --> A1
    end
```

**Why a reset beats a baseline here:** with `baselineOnMigrate=true`, a legacy database gets stamped at v1 and never executes `V001`–`V004`, while every fresh database does. The two then diverge permanently, and the divergence is invisible — `flyway info` reports both as up to date. That is a worse failure mode than a loud `role "authenticator" already exists` on a database with no production data in it.

**If history and actual schema disagree:** validation fails on the next run with the offending version named, and startup aborts before PostgREST comes up. In development the resolution is `make clean && make up`. `flyway baseline` and `flyway repair` are documented in troubleshooting as manual, advanced escape hatches — for future production adoption or history-table corruption — and are deliberately not exposed as Makefile targets.

**CI and all new environments** build the schema exclusively by replaying the chain from empty.

### D12 — Environment variables

| Variable | Status | Purpose |
| --- | --- | --- |
| `FLYWAY_VERSION` | **new** | pins the Flyway image; value `13.2.0-alpine` |
| `POSTGRES_DB`, `POSTGRES_USER`, `POSTGRES_PASSWORD` | reused | migration + secret-sync connection |
| `POSTGRES_VERSION`, `POSTGRES_PORT` | unchanged | — |
| `POSTGREST_AUTHENTICATOR_PASSWORD` | reused, **relocated** | consumed by `db-secrets` and by PostgREST; **no longer** injected into the `db` container's environment |
| `PGRST_JWT_SECRET` | reused, **relocated** | consumed by `db-secrets` and by PostgREST; **no longer** read by an initdb script |
| `PGRST_DB_SCHEMAS`, `POSTGREST_VERSION`, `POSTGREST_PORT`, `SWAGGER_VERSION`, `SWAGGER_PORT` | unchanged | — |

One new variable, no duplication. The relocations matter: `db` currently receives the whole `.env` via `env_file` so that `initdb` can `\getenv` the secrets. Once `initdb` is gone, the database container has no reason to hold the JWT secret — but `env_file: .env` also supplies `POSTGRES_DB/USER/PASSWORD`, which it still needs. The implementation task is to narrow `db` to explicit `environment:` entries rather than the blanket `env_file`, so the JWT secret is not sitting in the database container's environment for no reason.

### D13 — `.env` secret hygiene, in scope

`.env` is currently **tracked by Git** (confirmed: `git ls-files` lists it) and holds live values for `POSTGRES_PASSWORD`, `POSTGREST_AUTHENTICATOR_PASSWORD`, and `PGRST_JWT_SECRET`. There is no `.gitignore`.

This change is the wrong one to leave that unfixed. Its entire premise is that secrets are values, not structure, and that they live in `.env` rather than in SQL — a premise that is hollow while `.env` itself is committed. The work is small and belongs here:

1. Add `.gitignore` containing `.env`.
2. `git rm --cached .env` — untrack it while leaving the developer's working copy in place, so nobody's local stack breaks.
3. Add `.env.example`, tracked, carrying **every** variable name with placeholder values only. Secret-bearing variables get obvious non-values (`CHANGE_ME`), never a working credential. Non-secret settings (`POSTGRES_VERSION`, ports, `FLYWAY_VERSION=13.2.0-alpine`, `PGRST_DB_SCHEMAS`) carry their real defaults, since those are configuration rather than credentials.
4. Document setup: `cp .env.example .env`, then fill in local secret values.

**Rotation.** The three credentials above are in Git history and must be treated as compromised. Untracking `.env` removes them from the working tree, not from history. The README states plainly that any value ever committed must be replaced with a freshly generated one — and the mechanism for doing so is already part of this change: edit `.env`, `make secrets`, restart PostgREST. Rewriting Git history is out of scope for a development-stage repository whose credentials only ever protected a local Docker network; regenerating the values is the proportionate response.

**Secret values must not appear in:** Flyway migrations, any committed SQL, the Makefile, Docker Compose literals, or `.env.example`. Compose references them only as `${VAR}` interpolations.

**Not in scope:** a secrets manager, Docker secrets, or encrypted-at-rest `.env`. Overkill for local development, and the `db-secrets` step already gives a clean seam to swap the source later.

### D14 — Makefile surface

| Target | Behavior |
| --- | --- |
| `up` | stop `postgrest` + `swagger` → db → wait healthy → `migrate` → `db-secrets` → `swagger-docs` → start `postgrest` + `swagger`; aborts on first failure, leaving the API down (D7) |
| `migrate` | `docker compose run --rm migrate` against a running stack |
| `migration-info` | `run --rm migrate info` — read-only status listing |
| `migration-validate` | `run --rm migrate validate` — checksum/history check, applies nothing |
| `secrets` | `run --rm db-secrets` — rotation entry point |
| `docs` | unchanged |
| `down`, `restart`, `logs`, `ps` | unchanged |
| `clean` | unchanged — the only destructive path, still explicitly warned |

Existing naming (`up`/`down`/`docs`/`clean`, `▶`/`✓`/`⚠` prefixes, `@`-silenced recipes) is followed. `migration-info` / `migration-validate` are spelled out rather than abbreviated to match the existing unabbreviated style.

`command:` in the compose definition is `["migrate"]`; `docker compose run --rm migrate info` overrides it, so one service definition serves all three operations.

## Risks / Trade-offs

| Risk | Mitigation |
| --- | --- |
| Every developer must reset their database once; unpushed local data is lost | Called out as **BREAKING** in the proposal, documented in the README with the exact command, and cheap — the data is disposable test data by definition at this stage |
| Removing `IF NOT EXISTS` guards makes migrations fail on any drifted database | Intended. Failure is the feature. Development recovery is `make clean && make up`, documented in troubleshooting |
| `CREATE ROLE` is cluster-scoped, so `V001` fails if the cluster already has the roles from another database | Documented; supported topology is one application database per cluster. Loud failure over silent divergence |
| Flyway image version drift changes checksum or validation behavior | Version pinned in `.env`; bumping it is a reviewable diff. Bump procedure: bump → `make migration-validate` → `make clean && make up` |
| Migration identity is the bootstrap superuser | Acceptable for local development (same identity `initdb` uses today). Dedicated `flyway_migrator` recorded as an explicit production follow-up, including the `ALTER DEFAULT PRIVILEGES` grantor caveat |
| Converting ~1500 lines of SQL by hand can drop a GRANT, a policy, or a `FORCE ROW LEVEL SECURITY` | The verification task group tests behavior, not file diffs: cross-user RLS denial, anon denial, admin access, and the full auth + CRUD path — a dropped GRANT or policy fails a test rather than shipping quietly |
| A future migration sets a comment on schema `public` and clobbers the Swagger description | Stated as an explicit authoring rule (D10); the mechanism is `COMMENT ON SCHEMA public`, so the collision is a known, named hazard |
| Committed credentials remain in Git history after `.env` is untracked | Untracking stops further exposure; rotation of all three values is a documented required step (D13). History rewrite judged disproportionate for local-only development credentials |
| A developer pulls after `.env` is untracked and has no `.env`, so nothing starts | `.env.example` is tracked and `cp .env.example .env` is the documented first step; `docker compose config` fails loudly on unset variables rather than starting a half-configured stack |
| `make up` failing now takes the API down, where previously a stale API kept serving | Intended (D7) — serving traffic on a half-migrated database is the failure being prevented. The recovery is the same command, re-run |
| Adding a fourth migration file (splitting `02-auth.sql`) diverges from the three-script layout reviewers know | Split follows an existing dependency boundary; the migration mapping table in the tasks makes every object's destination explicit |

## Migration Plan

1. Author `migrations/V001`–`V004` from the initdb scripts, dropping psql meta-commands and idempotence guards, excluding all secret values. Persian comment style and banner headers are preserved per project convention.
2. Add the `migrate` and `db-secrets` Compose services; remove the `initdb` mount; add `profiles: ["tools"]` to all one-shot services; drop `swagger`'s `swagger-docs` dependency; narrow `db`'s environment.
3. Extend the Makefile, including the leading `stop postgrest swagger` in `up` (D7).
4. Untrack `.env`, add `.gitignore` and `.env.example`, document setup and credential rotation (D13).
5. Verify against a fresh volume: full chain applies, `flyway_schema_history` populated, signup/login work, per-user CRUD works, cross-user access denied, anon denied, Swagger description present.
6. Verify idempotence: `make down && make up` applies nothing and preserves data.
7. Verify incrementality with a scratch `V005`; verify checksum enforcement by editing an applied file; verify the failure path from a **running** stack leaves both `postgrest` and `swagger` stopped. Remove scratch artifacts and reset afterwards.
8. Delete `initdb/` only once every object from the mapping table is accounted for and step 5 passes identically.
9. Update `README` and `openspec/config.yaml` (its context still describes `initdb/` conventions and idempotence rules that this change reverses).

**Rollback:** the change is not yet applied to any shared environment, so rollback is `git revert` plus `make clean && make up` to rebuild from the restored `initdb/` scripts. Once merged, the forward-fix rule applies to the schema.

## Open Questions

None blocking. Deferred, safely answerable later without changing the specs or the task breakdown:

- Whether a repeatable migration (`R__`) is worth introducing for function bodies once functions start changing frequently. Not needed for the initial chain.
- Whether `migration-validate` should also run inside `make up` before `migrate`. `validateOnMigrate=true` already covers it; a separate pre-step would only change where the error surfaces.

## Follow-ups (out of scope, deliberately not bundled)

`.env` hygiene is **no longer** a follow-up — it is in scope, see D13.

1. Pin `POSTGREST_VERSION` and `SWAGGER_VERSION` instead of `latest`.
2. Review whether the JWT signing secret should live in `auth.jwt_config` at all, versus a `SECURITY DEFINER` function reading a server-side setting or an external signer.
3. Introduce a dedicated `flyway_migrator` role for non-local environments, accounting for the `ALTER DEFAULT PRIVILEGES` grantor change.
4. Rewrite Git history to purge the previously committed credentials, if the project's threat model ever warrants it beyond rotation.
