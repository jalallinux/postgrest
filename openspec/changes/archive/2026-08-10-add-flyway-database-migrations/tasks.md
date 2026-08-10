## 1. Migration foundation

- [x] 1.1 Verify the pinned Flyway image `flyway/flyway:13.2.0-alpine`: confirm it pulls, that its bundled PostgreSQL JDBC driver connects to this PostgreSQL 18 instance, and that `flyway info` succeeds against the running `db`. Set `FLYWAY_VERSION=13.2.0-alpine`. **The version is decided — do not substitute another tag.** If any check fails, stop and raise it as a blocker rather than upgrading.
- [x] 1.2 Create the `migrations/` directory and add a `migrations/README.md` stating the authoring rules from design D4: `V<NNN>__<snake_case>.sql`, never edit an applied migration, never reuse a version, no `IF NOT EXISTS` as a drift shield, no secrets, no `COMMENT ON SCHEMA public`.
- [x] 1.3 Add the one-shot `migrate` service to `docker-compose.yml` per design D2 — pinned image, `profiles: ["tools"]`, `FLYWAY_URL/USER/PASSWORD/LOCATIONS/CONNECT_RETRIES`, `FLYWAY_BASELINE_ON_MIGRATE=false`, `FLYWAY_VALIDATE_ON_MIGRATE=true`, `FLYWAY_CLEAN_DISABLED=true`, `./migrations:/flyway/sql:ro`, `depends_on: db: service_healthy`, `command: ["migrate"]`.
- [x] 1.4 Add `FLYWAY_VERSION` to `.env` and verify `docker compose config` resolves the `migrate` service with no unset-variable warnings.
- [x] 1.5 Smoke-test the empty chain: with `migrations/` containing no SQL files, run `docker compose run --rm migrate info` against a fresh `db` and confirm it connects, reports an empty schema history, and exits zero.

## 2. Convert initdb SQL into migrations

Object destinations are fixed by this mapping; no object may be dropped or relocated without updating it.

| Source | Destination | Note |
| --- | --- | --- |
| `01-init.sql` roles, role GRANTs, schema `public` REVOKE/GRANT, blanket table/sequence privileges, all `ALTER DEFAULT PRIVILEGES`, `current_user_id()`, `current_jwt_role()` | `V001__roles_and_privileges.sql` | `\getenv`/`\gexec` removed; `authenticator` created with **no** password |
| `01-init.sql` `POSTGREST_AUTHENTICATOR_PASSWORD` value | `db-secrets` | secret value, not structure |
| `02-auth.sql` schema `extensions`, `pgcrypto`, schema `auth`, `auth.users`, `users_email_lower_unique`, `auth.jwt_config` (empty), auth-schema REVOKEs and default privileges | `V002__extensions_and_auth_schema.sql` | storage layer |
| `02-auth.sql` `auth.base64url`, `auth.sign_jwt`, `auth.create_access_token`, `public.signup`, `public.login`, their REVOKE/GRANTs | `V003__auth_functions_and_rpc.sql` | behavior layer |
| `02-auth.sql` `INSERT INTO auth.jwt_config` (secret value) | `db-secrets` | secret value, not structure |
| `03-todos.sql` `public.todos`, FK, both indexes, `set_updated_at()`, trigger, GRANTs, `ENABLE`+`FORCE ROW LEVEL SECURITY`, all five policies | `V004__todos.sql` | FK `DO`-block guard replaced by a bare `ALTER TABLE ... ADD CONSTRAINT` |
| `NOTIFY pgrst` calls | `db-secrets` (final step) | one reload after preparation completes |
| `docs/swagger-description.md` | `swagger-docs` (unchanged) | prose, not structure |

- [x] 2.1 Write `V001__roles_and_privileges.sql`: create the four roles (`authenticator LOGIN NOINHERIT` with no password), grant the three API roles to `authenticator`, carry over the `public` schema REVOKE/GRANTs, blanket table/sequence privileges, and every `ALTER DEFAULT PRIVILEGES` block verbatim. Preserve the Persian banner-comment style.
- [x] 2.2 Add `public.current_user_id()` and `public.current_jwt_role()` with their REVOKE/GRANTs to `V001` — both must exist before `V004` uses `current_user_id()` as a column DEFAULT and inside policies.
- [x] 2.3 Write `V002__extensions_and_auth_schema.sql`: schema `extensions`, `CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions` (guard justified per D4), schema `auth` with its REVOKEs, `auth.users`, `users_email_lower_unique`, `auth.jwt_config` **created empty**, and the `auth` default-privilege blocks.
- [x] 2.4 Write `V003__auth_functions_and_rpc.sql`: `auth.base64url`, `auth.sign_jwt`, `auth.create_access_token`, `public.signup`, `public.login` — bodies, `SECURITY DEFINER`, `SET search_path`, and every REVOKE/`GRANT EXECUTE ... TO anon` carried over unchanged.
- [x] 2.5 Write `V004__todos.sql`: `public.todos` with its CHECK constraint and `current_user_id()` DEFAULT, the FK to `auth.users` as a bare `ADD CONSTRAINT`, both indexes, `set_updated_at()` + trigger, GRANTs to `app_user`/`app_admin`, `ENABLE` and `FORCE ROW LEVEL SECURITY`, and all five policies (`todos_select_own`, `todos_insert_own`, `todos_update_own` with both `USING` and `WITH CHECK`, `todos_delete_own`, `todos_admin_all`).
- [x] 2.6 Strip every drift-shielding guard introduced for initdb: `DROP POLICY IF EXISTS`, `CREATE TABLE IF NOT EXISTS`, `CREATE INDEX IF NOT EXISTS`, the FK `DO` block. Keep only the two guards justified in D4. Re-read all four files and confirm no password, JWT secret, or credential literal appears anywhere.
- [x] 2.7 Apply the full chain against a fresh volume (`make clean`, start `db`, `docker compose run --rm migrate`) and confirm all four migrations succeed and `flyway_schema_history` contains exactly four success rows.

## 3. Secret synchronization

- [x] 3.1 Add the one-shot `db-secrets` service to `docker-compose.yml`, modeled on `swagger-docs` (postgres image, `psql -v ON_ERROR_STOP=1`), with `profiles: ["tools"]` and `depends_on: db: service_healthy`.
- [x] 3.2 Implement its script: fail with an explicit named error if `POSTGREST_AUTHENTICATOR_PASSWORD` or `PGRST_JWT_SECRET` is unset/empty; `ALTER ROLE authenticator PASSWORD`; upsert `auth.jwt_config`; `NOTIFY pgrst, 'reload schema'`. Pass secrets via `--set` and reference them as `:'var'` — never interpolate into SQL text.
- [x] 3.3 Verify idempotence and fail-fast: run `docker compose run --rm db-secrets` three times (all exit zero, end state unchanged), then run it once with `PGRST_JWT_SECRET` blanked and confirm it exits non-zero naming the variable, with no partial write.

## 4. Compose and startup orchestration

- [x] 4.1 Remove the `./initdb:/docker-entrypoint-initdb.d:ro` mount from the `db` service.
- [x] 4.2 Narrow the `db` service from blanket `env_file: .env` to explicit `POSTGRES_DB`/`POSTGRES_USER`/`POSTGRES_PASSWORD` entries, so the JWT secret and authenticator password are no longer present in the database container's environment (design D12).
- [x] 4.3 Remove `swagger-docs` from the `swagger` service's `depends_on` and add `profiles: ["tools"]` to `swagger-docs` (design D9). Confirm a bare `docker compose up -d` starts only `db`, `postgrest`, and `swagger`.
- [x] 4.4 Rewrite the `make up` recipe to the D7 order: **`docker compose stop postgrest swagger` first** → `up -d db` → poll until healthy → `run --rm migrate` → `run --rm db-secrets` → `run --rm swagger-docs` → `up -d postgrest swagger`. The leading `stop` is the only step permitted to use `|| true` (the services may not exist yet); it is also the only step whose output is suppressed.
- [x] 4.5 Audit the `up` recipe for swallowed failures: confirm no `|| true`, `; true`, or output redirection hides the exit status or the diagnostic of the `migrate`, `db-secrets`, or `swagger-docs` steps. A failed migration must print which version failed.
- [x] 4.6 Add Makefile targets `migrate`, `migration-info`, `migration-validate`, and `secrets`; add them to `.PHONY`; match the existing `▶`/`✓` output style.
- [x] 4.7 Confirm no one-shot container is left behind after a successful `make up` (`docker compose ps -a` shows no `migrate`, `db-secrets`, or `swagger-docs` container).

## 5. Secret hygiene for `.env`

- [x] 5.1 Add `.gitignore` containing `.env` (the repository currently has no `.gitignore`).
- [x] 5.2 Run `git rm --cached .env` to untrack it while leaving the working copy in place, and confirm `git status` shows `.env` as ignored rather than deleted or modified.
- [x] 5.3 Create and track `.env.example` with every variable name present in `.env`. Secret-bearing variables (`POSTGRES_PASSWORD`, `POSTGREST_AUTHENTICATOR_PASSWORD`, `PGRST_JWT_SECRET`) get placeholder values such as `CHANGE_ME` — never a working credential. Non-secret settings (`POSTGRES_VERSION`, `POSTGRES_DB`, ports, `PGRST_DB_SCHEMAS`, `FLYWAY_VERSION=13.2.0-alpine`) carry their real defaults.
- [x] 5.4 Grep the repository for the three live secret values and confirm none appears in any migration, committed SQL file, the Makefile, `docker-compose.yml`, or `.env.example`. Compose must reference them only as `${VAR}`.
- [x] 5.5 Verify a clean-clone path: from a copy of the repository with no `.env`, confirm `cp .env.example .env` plus filled-in secrets produces a working `make up`, and that leaving a placeholder in place fails loudly rather than starting a half-configured stack.

## 6. Retire initdb

- [x] 6.1 Walk the section 2 mapping table object by object against the three initdb scripts and confirm every object has a destination that is implemented. Record any object with no destination as a blocker rather than deleting it.
- [x] 6.2 Delete `initdb/01-init.sql`, `initdb/02-auth.sql`, `initdb/03-todos.sql`, and the `initdb/` directory. Confirm no remaining reference to `docker-entrypoint-initdb.d` exists in the repository.
- [x] 6.3 Run `make clean && make up` and confirm fresh-database behavior is identical to before deletion.

## 7. Verification

- [x] 7.1 **Fresh database**: `make clean && make up`. Confirm all four migrations applied, `flyway_schema_history` has four success rows, `make migration-info` shows no pending migrations, and `db`, `postgrest`, `swagger` are all running.
- [x] 7.2 **Repeated startup**: create a user and a todo, then `make down && make up`. Confirm the migration step reports the schema up to date and applies nothing, and that both the user row and the todo row survive.
- [x] 7.3 **Incremental migration**: add a scratch `V005__add_todo_priority.sql`, run `make migrate` against the running stack, and confirm only `V005` is applied, exactly one history row is added, and no service restarted. Then remove it and `make clean && make up`.
- [x] 7.4 **Failure path from a running stack** — the lifecycle test for D7. Execute in order: (1) bring up a healthy complete stack and confirm `postgrest` and `swagger` are running; (2) add a deliberately failing migration; (3) run `make up`; (4) confirm `make up` exits non-zero and names the failing version; (5) confirm `postgrest` is **not running**; (6) confirm `swagger` is **not running**; (7) remove the failing migration; (8) run `make up`; (9) confirm migrations succeed and both runtime services come back up.
- [x] 7.5 **Checksum enforcement**: edit an applied migration file, run `make up`, and confirm the run fails with a checksum mismatch naming the version and that `postgrest` is left stopped. Restore the file and reset.
- [x] 7.6 **Legacy-database refusal**: against a database that already has the objects but an emptied schema-history table, confirm the migration run fails rather than baselining (proves `baselineOnMigrate` is off).
- [x] 7.7 **Auth and CRUD**: signup, login, and full create/read/update/delete of a todo by its owner.
- [x] 7.8 **RLS cross-user isolation**: sign up User A and User B, create a todo as each, and confirm via the API that A cannot read, update, or delete B's todo, and that an anonymous request to `/todos` is refused.
- [x] 7.9 **db-secrets rerun and rotation**: run `make secrets` twice against the running stack and confirm both succeed with unchanged end state; then change `PGRST_JWT_SECRET` in `.env`, run `make secrets`, restart `postgrest`, and confirm newly issued tokens verify while no migration file changed and `make migration-info` is unchanged.
- [x] 7.10 **Swagger independence**: edit `docs/swagger-description.md`, run `make docs`, and confirm the new text appears in the OpenAPI output with no migration added and migration status unchanged.
- [x] 7.11 **One-shot containers**: after a successful `make up`, confirm `docker compose ps -a` lists `db`, `postgrest`, and `swagger` only — no `migrate`, `db-secrets`, or `swagger-docs` container remains.

## 8. Documentation

- [x] 8.1 Add a README section covering the migration workflow: authoring a new migration, `make migrate` / `make migration-info` / `make migration-validate`, and the forward-only fix rule.
- [x] 8.2 Document the one-time adoption step (`make clean && make up`) prominently, stating that existing development databases are discarded and no baseline path is supported.
- [x] 8.3 Document local setup: `cp .env.example .env`, then supply local secret values. State explicitly that `POSTGRES_PASSWORD`, `POSTGREST_AUTHENTICATOR_PASSWORD`, and `PGRST_JWT_SECRET` are never committed, and that any credential previously committed must be regenerated.
- [x] 8.4 Document secret rotation: edit `.env` → `make secrets` → restart PostgREST when the changed value is one PostgREST also holds.
- [x] 8.5 Document the startup contract: `make up` stops the API before migrating, and a failed preparation step leaves the API down by design.
- [x] 8.6 Add a troubleshooting section: checksum mismatch, `role already exists` on a shared cluster, failed migration recovery, missing `.env`, and `flyway baseline` / `flyway repair` described as manual advanced escape hatches only.
- [x] 8.7 Update `openspec/config.yaml` — its context still describes `initdb/*.sql`, numbered-prefix conventions, and the "make new files idempotent" rule that this change reverses. Replace with the `migrations/` + `db-secrets` + `swagger-docs` ownership model and the new Makefile targets.
- [x] 8.8 Record the remaining design follow-ups (pinning `POSTGREST_VERSION`/`SWAGGER_VERSION`; reviewing JWT secret storage; a dedicated `flyway_migrator` role for production; optional Git history purge) where the team will see them.
- [x] 8.9 **Final verification — real HTTP calls against the PostgREST port.** After `make clean && make up`, against `http://localhost:${POSTGREST_PORT}`: `POST /rpc/signup` for User A and User B; `POST /rpc/login` as A; `POST /todos` as A; `GET /todos` as A returns only A's row; `PATCH` and `DELETE` A's own row succeed; A's token against B's todo id returns no rows / no effect; an unauthenticated `GET /todos` is refused; and `GET /` returns an OpenAPI document whose description matches `docs/swagger-description.md`.
