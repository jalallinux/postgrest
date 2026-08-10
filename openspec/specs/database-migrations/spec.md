# database-migrations

## Purpose

Defines how the database schema is versioned, evolved, and verified: every structural object in the database originates from an ordered, checksummed chain of migration files that can be replayed from empty to produce an identical schema, and that can be extended incrementally against a live database without destroying data.

## Requirements

### Requirement: Migrations are the sole source of database structure

All database structure — schemas, extensions, roles, tables, columns, constraints, indexes, sequences, functions, triggers, GRANTs, default privileges, and RLS policies — SHALL be created exclusively by versioned migration files. No structural object may be created by a PostgreSQL initialization hook, by a manual session, or by any other service in the stack.

#### Scenario: Fresh database built entirely from migrations

- **WHEN** a completely empty PostgreSQL volume is started and the migration chain is applied
- **THEN** every role (`authenticator`, `anon`, `app_user`, `app_admin`), the `auth` and `extensions` schemas, `auth.users`, `auth.jwt_config`, `public.todos`, all helper functions, all GRANTs, and all RLS policies exist
- **AND** no database initialization hook directory is mounted into the PostgreSQL container

#### Scenario: Structural change requires a migration

- **WHEN** a developer needs to add a column, index, constraint, policy, or function
- **THEN** the change is expressed as a new migration file
- **AND** the change is applied to an existing database without deleting the data volume

#### Scenario: Two databases built from the same chain match

- **WHEN** two separate empty databases each apply the same complete migration chain
- **THEN** the resulting schemas are structurally identical

### Requirement: Migration file naming and ordering

Versioned migration files SHALL be named `V<NNN>__<snake_case_description>.sql`, where `<NNN>` is a zero-padded three-digit integer that is unique across the migration directory and monotonically increasing in intended application order. Descriptions SHALL state the change, not the date or author.

#### Scenario: Valid migration name accepted

- **WHEN** a file named `V004__add_todo_priority.sql` is added to the migration directory
- **THEN** the migration tool recognizes it as version `004` with description `add todo priority`
- **AND** it is applied after version `003` and before any higher version

#### Scenario: Duplicate version rejected

- **WHEN** two migration files declare the same version number
- **THEN** the migration run fails with an explicit error
- **AND** no partial version is recorded as applied

#### Scenario: Version numbers are not reused after deletion

- **WHEN** a migration file that has already been applied to any shared environment is deleted from the repository
- **THEN** its version number SHALL NOT be reassigned to a different migration

### Requirement: Applied migrations are immutable

Once a versioned migration has been applied to any database, its contents SHALL NOT be edited. Corrections SHALL be delivered as a new, higher-versioned migration. The migration tool SHALL detect edits to applied migrations via checksum comparison and SHALL refuse to proceed.

#### Scenario: Editing an applied migration is detected

- **WHEN** the contents of an already-applied migration file are modified and migrations are run again
- **THEN** the run fails with a checksum mismatch naming the offending version
- **AND** no further migrations are applied
- **AND** the application services do not start

#### Scenario: Correcting a mistake in an applied migration

- **WHEN** an applied migration created an object incorrectly
- **THEN** the fix is delivered as a new higher-versioned migration that alters or replaces the object
- **AND** the original migration file is left untouched

#### Scenario: Editing an unapplied migration is permitted

- **WHEN** a developer edits a migration that has not yet been applied to any database
- **THEN** the edit is permitted without error

### Requirement: Forward-only migration with no automated rollback

The migration strategy SHALL be forward-only. No undo or down scripts are maintained. Recovery from a bad migration SHALL be a new corrective migration, or — in local development only — a full volume reset.

#### Scenario: Bad migration is corrected forward

- **WHEN** a migration is discovered to have produced an unwanted schema state after being applied
- **THEN** a new higher-versioned migration corrects the state
- **AND** no rollback script is executed against the database

### Requirement: Migrations run transactionally and fail atomically

Each versioned migration SHALL be applied inside a transaction wherever PostgreSQL permits it, so that a failing statement leaves no partially applied migration. A migration containing a statement that cannot run inside a transaction SHALL explicitly declare that it is non-transactional and SHALL be kept as small as possible.

#### Scenario: Failure mid-migration leaves no partial state

- **WHEN** a migration's third statement raises an error
- **THEN** the effects of that migration's earlier statements are rolled back
- **AND** the migration is not recorded as successfully applied
- **AND** the overall migration run exits non-zero

#### Scenario: Previously applied migrations are unaffected by a later failure

- **WHEN** version `005` fails while versions `001` through `004` succeeded in the same run
- **THEN** versions `001` through `004` remain recorded as applied
- **AND** re-running migrations after fixing `005` applies only `005` and beyond

### Requirement: Migrations detect unexpected schema state rather than masking it

Migration SQL SHALL NOT use existence guards (`IF NOT EXISTS`, `CREATE OR REPLACE`, `DROP ... IF EXISTS`) for the purpose of tolerating an unknown pre-existing schema. Guards are permitted only where they express genuine intent — for example replacing a function body that a later migration deliberately redefines, or an extension whose creation is legitimately conditional.

#### Scenario: Unexpected pre-existing object surfaces as an error

- **WHEN** a migration creates a table that unexpectedly already exists in the target database
- **THEN** the migration fails loudly and names the conflicting object
- **AND** the schema state is not silently accepted as correct

### Requirement: Migration state is inspectable and verifiable on demand

Operators SHALL be able to inspect which migrations are applied, pending, or failed, and to validate local migration files against the recorded history, without applying any change to the database.

#### Scenario: Inspecting migration status

- **WHEN** an operator requests migration status
- **THEN** the output lists each migration version with its description and state (applied, pending, or failed)
- **AND** the database is not modified

#### Scenario: Validating without migrating

- **WHEN** an operator requests migration validation and local files match the recorded history
- **THEN** validation reports success and exits zero
- **AND** no migration is applied

### Requirement: Re-running migrations against an up-to-date database is a no-op

Running migrations against a database whose schema history already matches the migration chain SHALL apply nothing, exit successfully, and leave all data intact.

#### Scenario: Repeated startup applies nothing

- **WHEN** the stack is stopped and started again without any new migration files
- **THEN** the migration run reports the schema is up to date
- **AND** exits zero
- **AND** all rows previously stored in `auth.users` and `public.todos` are still present

#### Scenario: Only new migrations are applied

- **WHEN** a single new migration file is added to a chain that is otherwise fully applied
- **THEN** only that migration is executed
- **AND** the recorded history gains exactly one new entry

### Requirement: Adoption requires a clean database, not a baseline

Databases created before migrations existed SHALL be recreated from empty rather than baselined. Automatic baselining SHALL NOT be enabled, so that a database with pre-existing objects and no migration history fails visibly instead of silently skipping the chain.

#### Scenario: Legacy database is not silently accepted

- **WHEN** migrations are run against a database that already contains application objects but has no migration history
- **THEN** the run fails rather than stamping the existing schema as a baseline
- **AND** the operator is directed to recreate the database from empty

#### Scenario: Documented adoption path

- **WHEN** a developer holding a pre-migration database follows the documented adoption path
- **THEN** the volume is destroyed and recreated
- **AND** the full migration chain is applied from version `001`

### Requirement: Migrations contain no secrets

No committed migration file SHALL contain a password, signing key, token, or any other environment-specific credential value.

#### Scenario: Role created without a password in SQL

- **WHEN** a migration creates a login-capable role
- **THEN** the migration contains no password literal and no password-bearing placeholder
- **AND** the role's password is set afterwards by the secret synchronization step

#### Scenario: Secret-bearing table created empty

- **WHEN** a migration creates the table that holds the JWT signing secret
- **THEN** the migration inserts no secret value
