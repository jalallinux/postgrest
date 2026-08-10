# PostgREST API

A REST API where PostgreSQL *is* the backend. No application server, no ORM —
all logic lives in SQL, and authorization is enforced by PostgreSQL roles,
GRANTs, and Row Level Security.

```
Client → PostgREST → PostgreSQL
             ↑
        authenticator → anon / app_user / app_admin
```

## Setup

```bash
cp .env.example .env
```

Then fill in every `CHANGE_ME` value in `.env`:

| Variable | Notes |
| --- | --- |
| `POSTGRES_PASSWORD` | PostgreSQL superuser password |
| `POSTGREST_AUTHENTICATOR_PASSWORD` | password for the `authenticator` login role |
| `PGRST_JWT_SECRET` | HS256 signing secret, **minimum 32 characters** |

Generate secrets with `openssl rand -base64 48`.

`.env` is git-ignored and must never be committed. Startup fails loudly if a
required secret is unset, still set to `CHANGE_ME`, or shorter than 32 characters.

> **If a credential was ever committed to this repository, regenerate it.**
> Removing `.env` from tracking does not remove past values from Git history.
> Rotation is cheap — see [Secret rotation](#secret-rotation).

Then:

```bash
make up
```

| Service | URL |
| --- | --- |
| PostgREST | http://localhost:4000 |
| Swagger UI | http://localhost:8080 |
| PostgreSQL | localhost:5432 |

## Ownership model

Three concerns, three mechanisms — do not mix them:

```
migrations/    versioned database structure     Flyway, pinned
db-secrets     environment-specific secrets     one-shot psql, idempotent
swagger-docs   editable API documentation       one-shot psql
```

## Database migrations

`migrations/` is the single source of truth for all database structure. There is
no `initdb/` directory — a database is built by replaying the migration chain
from empty.

```bash
make migrate             # apply pending migrations
make migration-info      # what is applied / pending
make migration-validate  # check local files against recorded history
```

To change the schema, add a file:

```
migrations/V005__create_projects.sql
```

then `make migrate`. Only pending migrations run.

**Applied migrations are immutable.** Flyway stores a checksum; editing an
applied file makes the next run fail validation. Fix mistakes forward with a new,
higher-versioned migration. Full authoring rules are in
[`migrations/README.md`](migrations/README.md).

### Adopting migrations (one time)

If you have a database created before migrations existed, recreate it:

```bash
make clean && make up
```

Existing development data is discarded. There is no baseline path — `baselineOnMigrate`
is deliberately disabled, so a database with pre-existing objects and no migration
history fails loudly instead of silently skipping the chain. CI and all new
environments build the schema exclusively by replaying migrations.

## Startup contract

`make up` runs in this order and stops at the first failure:

```
stop postgrest + swagger    ← API goes dark first
        ↓
start PostgreSQL, wait until healthy
        ↓
run migrations              ← fail here and nothing below runs
        ↓
sync secrets
        ↓
sync Swagger description
        ↓
start postgrest + swagger
```

The API is stopped **before** migrating on purpose. If a migration fails, the
old PostgREST process must not keep serving traffic against a half-migrated
database. A failed `make up` therefore leaves the database running and the API
down — fix the migration and re-run `make up` to bring it back.

## Secret rotation

```bash
# 1. edit .env
# 2.
make secrets
# 3. restart PostgREST if you changed a value PostgREST also holds
#    (PGRST_JWT_SECRET, POSTGREST_AUTHENTICATOR_PASSWORD)
docker compose up -d --force-recreate postgrest
```

No migration is involved. `make secrets` is idempotent and safe to re-run.

## API documentation

`docs/swagger-description.md` is the source of truth for the OpenAPI
description. Edit it, then:

```bash
make docs
```

No migration required — documentation and schema version independently.

## Commands

| Command | Description |
| --- | --- |
| `make up` | Start the stack (migrations + secrets + docs, then API) |
| `make down` | Stop and remove containers |
| `make restart` | `down` then `up` |
| `make migrate` | Apply pending migrations |
| `make migration-info` | Show applied / pending migrations |
| `make migration-validate` | Validate migrations against history |
| `make secrets` | Apply / rotate secrets |
| `make docs` | Sync the Swagger description |
| `make ps` | Container status |
| `make logs` | Follow logs |
| `make clean` | **Destructive** — removes containers *and the database volume* |

## Authentication

```
POST /rpc/signup   { "email": "...", "password": "..." }
POST /rpc/login    { "email": "...", "password": "..." }
```

Both return an HS256 JWT with claims `sub` (user UUID), `role`, `iat`, `exp`.
Passwords are bcrypt-hashed via pgcrypto. User records live in the private
`auth` schema and are never exposed through the API.

Send the token as `Authorization: Bearer <token>`. PostgREST verifies it and
switches from `authenticator` to the role named in the claim. Row Level Security
then restricts rows to `user_id = current_user_id()`.

## Troubleshooting

**`Migration checksum mismatch for migration version NNN`**
An applied migration file was edited. Restore the original content and deliver
the change as a new, higher-versioned migration. In local development,
`make clean && make up` also resolves it.

**`role "authenticator" already exists` on `V001`**
The database already has application objects but no migration history — a
pre-migration database, or a second database sharing one PostgreSQL cluster.
The supported topology is one application database per cluster. In development,
`make clean && make up`.

**A migration failed**
PostgreSQL rolls back the whole migration, so nothing partial is recorded. Fix
the SQL and re-run `make up` — no repair step is needed. PostgREST stays down
until migrations succeed.

**`PGRST_JWT_SECRET is not set` / `is still the placeholder value`**
`.env` is missing or still contains `CHANGE_ME`. Copy `.env.example` and fill in
real values.

**JWT signing secret is missing or too short**
`PGRST_JWT_SECRET` must be at least 32 characters, and `make secrets` must have
run against the database.

**Advanced escape hatches.** `flyway baseline` and `flyway repair` are *not*
exposed as Makefile targets, deliberately. `baseline` stamps an existing schema
as a starting point (relevant only for future production adoption); `repair`
rewrites recorded checksums, which can paper over a genuine edit-after-apply.
Run them manually and only when you know why:

```bash
docker compose run --rm migrate repair
```

## Known follow-ups

- `POSTGREST_VERSION` and `SWAGGER_VERSION` are still `latest` and should be pinned.
- The JWT signing secret lives in `auth.jwt_config`; worth reviewing against a
  server-side setting or external signer.
- Non-local environments should use a dedicated `flyway_migrator` role rather
  than the bootstrap superuser. Note that `ALTER DEFAULT PRIVILEGES` is
  per-grantor, so switching the migration identity later is not free.
- Credentials previously committed to Git history could be purged if the threat
  model ever warrants more than rotation.
