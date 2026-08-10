# Database migrations

`migrations/` is the **single source of truth** for database structure: schemas,
extensions, roles, tables, indexes, constraints, functions, triggers, GRANTs,
default privileges, and RLS policies.

There is no `initdb/` directory and no `/docker-entrypoint-initdb.d` mount. A
database is built by replaying this chain from empty.

```
migrations/   → versioned database structure   (Flyway)
db-secrets    → environment-specific secrets   (one-shot psql)
swagger-docs  → editable API documentation     (one-shot psql)
```

## Authoring rules

**Naming.** `V<NNN>__<snake_case_description>.sql` — three-digit zero-padded,
unique, monotonically increasing. Describe the change, not the date or author.

```
V005__create_projects.sql
V006__add_status_to_projects.sql
```

**Applied migrations are immutable.** Once a migration has run against any
database, never edit it. Flyway stores a checksum and refuses to proceed if the
file changed. Fix mistakes forward, with a new higher-versioned migration.

**Never reuse a version number**, even after deleting a file.

**Forward-only.** No undo scripts. Recovery from a bad migration is a corrective
migration, or — in local development only — `make clean && make up`.

**No drift shields.** Do not use `IF NOT EXISTS`, `CREATE OR REPLACE`, or
`DROP ... IF EXISTS` to tolerate an unknown pre-existing schema. Write bare
`CREATE TABLE`, `CREATE INDEX`, `CREATE POLICY`, `ALTER TABLE ... ADD CONSTRAINT`.
If one fails because the object already exists, the database is not in the state
the chain says it is — that is a signal, not noise.

Guards are permitted only where the conditional intent is real:

- `CREATE EXTENSION IF NOT EXISTS` — the extension may legitimately pre-exist.
- `CREATE OR REPLACE FUNCTION` — when a later migration deliberately redefines
  a body.

**No secrets.** No password, signing key, or credential value may appear in a
migration. Roles are created without passwords; `db-secrets` supplies them.

**No `COMMENT ON SCHEMA public`.** That comment is owned by `swagger-docs`,
which syncs it from `docs/swagger-description.md`. A migration touching it would
clobber the API description.

**Transactions.** Flyway wraps each migration in a transaction on PostgreSQL,
so a failure rolls back cleanly. If a future migration needs an operation that
genuinely cannot run in a transaction — `CREATE INDEX CONCURRENTLY` is the
canonical example — isolate it in its own file and mark it non-transactional.

Note that `ALTER TYPE ... ADD VALUE` *is* supported inside a transaction on
modern PostgreSQL; the new enum value simply cannot be used until commit. Adding
and then using an enum value means two migrations, not a non-transactional one.

## Workflow

```
write migrations/V00N__thing.sql
        ↓
make migrate            # applies pending migrations only
        ↓
make migration-info     # shows applied / pending
```

`make migration-validate` checks local files against the recorded history
without applying anything.

## Comment style

SQL comments are written in Persian with a banner header block per file.
Identifiers, table and column names, and code stay English.
