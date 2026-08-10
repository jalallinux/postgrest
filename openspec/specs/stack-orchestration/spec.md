# stack-orchestration

## Purpose

Defines the startup contract for the local stack: the order in which the database, migrations, secrets, documentation sync, and API services come up, the fail-fast behavior when any preparation step fails, and which services are long-running versus one-shot.

## Requirements

### Requirement: Ordered, fail-fast startup

Bringing the stack up SHALL first stop the runtime API services, then execute preparation steps in a fixed order — start the database, wait until it reports healthy, apply migrations, synchronize secrets, synchronize API documentation — and only then start the API and documentation UI services. Any preparation step that fails SHALL abort the startup with a non-zero exit status.

#### Scenario: Successful startup order

- **WHEN** the stack is brought up against a healthy environment
- **THEN** PostgREST and the Swagger UI are stopped first if they were running
- **AND** the database starts and becomes healthy
- **AND** migrations are applied
- **AND** secrets are synchronized
- **AND** the API documentation description is synchronized
- **AND** PostgREST and the Swagger UI start last

#### Scenario: Migration failure aborts startup

- **WHEN** a migration fails during startup
- **THEN** startup stops immediately with a non-zero exit status
- **AND** PostgREST is not started
- **AND** the Swagger UI is not started
- **AND** the failure output identifies the failing migration

#### Scenario: Secret synchronization failure aborts startup

- **WHEN** secret synchronization fails during startup
- **THEN** startup stops with a non-zero exit status
- **AND** PostgREST is not started

#### Scenario: Database never becomes healthy

- **WHEN** the database fails to reach a healthy state
- **THEN** migrations are not attempted
- **AND** no application service is started

### Requirement: A failed migration leaves no API serving traffic

Startup SHALL guarantee that no API service continues serving requests against a database whose migration sequence did not complete successfully — including when those services were already running from a previous session. Stopping the runtime services SHALL precede the migration attempt, so that an aborted startup leaves them stopped.

#### Scenario: Already-running API is taken down by a failing migration

- **WHEN** the stack is fully up and serving traffic, a failing migration is introduced, and the stack is brought up again
- **THEN** the startup exits non-zero and identifies the failing migration
- **AND** PostgREST is no longer running
- **AND** the Swagger UI is no longer running
- **AND** no HTTP request is served against the partially migrated database

#### Scenario: Recovery restores service

- **WHEN** the failing migration is corrected or removed and the stack is brought up again
- **THEN** migrations succeed
- **AND** PostgREST and the Swagger UI are running again

#### Scenario: Stopping absent services is not an error

- **WHEN** the stack is brought up for the first time and the API services do not yet exist
- **THEN** the stop step does not cause startup to fail
- **AND** startup proceeds to the database and migration steps

### Requirement: Service lifecycle classification

Each service in the stack SHALL be classified as long-running or one-shot, and one-shot services SHALL be removed after they complete.

#### Scenario: Long-running services remain up

- **WHEN** the stack has finished starting
- **THEN** the database, PostgREST, and the Swagger UI are running

#### Scenario: One-shot services are not left behind

- **WHEN** the stack has finished starting
- **THEN** no migration, secret-synchronization, or documentation-synchronization container remains present

#### Scenario: One-shot services do not start implicitly

- **WHEN** the whole stack is started with a single generic bring-up command
- **THEN** one-shot services are not started as an implicit dependency of a long-running service

### Requirement: Individually invocable operations

Migration, migration status inspection, migration validation, secret synchronization, and documentation synchronization SHALL each be invocable on their own against an already-running stack, without a full restart.

#### Scenario: Applying a new migration to a running stack

- **WHEN** a new migration file is added and the migrate operation is invoked against the running stack
- **THEN** only the new migration is applied
- **AND** the database, PostgREST, and the Swagger UI are not restarted

#### Scenario: Inspecting migration status independently

- **WHEN** the migration status operation is invoked
- **THEN** applied and pending migrations are reported
- **AND** no migration is applied

### Requirement: PostgREST connects with the least-privileged runtime identity

PostgREST SHALL connect to the database as the `authenticator` role and SHALL NOT connect as the migration identity or any superuser. The identity used to apply migrations SHALL be distinct from the identity used to serve API traffic.

#### Scenario: Runtime identity is authenticator

- **WHEN** PostgREST establishes its database connection
- **THEN** the connection uses the `authenticator` role
- **AND** that role has no direct privileges on application tables
- **AND** the role is switched per request to `anon`, `app_user`, or `app_admin` according to the request's JWT

#### Scenario: Migration identity is not reused at runtime

- **WHEN** migrations are applied
- **THEN** the connecting identity is the administrative database user, not `authenticator`
- **AND** no long-running service reuses that administrative identity

### Requirement: API documentation synchronization is independent of schema versioning

The editable API description document SHALL remain the source of truth for the OpenAPI description and SHALL be applied to the database by its own synchronization step. Changing the description SHALL NOT require a schema migration.

#### Scenario: Documentation edit needs no migration

- **WHEN** the API description document is edited and the documentation synchronization operation is invoked
- **THEN** the updated description is reflected in the OpenAPI output
- **AND** no migration file was added or modified
- **AND** migration status is unchanged

#### Scenario: Description content stays out of migrations

- **WHEN** migration files are inspected
- **THEN** none of them contains the API description prose

### Requirement: Destructive reset is explicit and separate

Deleting the database volume SHALL be available only through an explicitly destructive, separately named operation, and SHALL NOT occur as part of normal startup, restart, or shutdown.

#### Scenario: Normal restart preserves data

- **WHEN** the stack is stopped and started again
- **THEN** all previously stored data is still present

#### Scenario: Reset is opt-in

- **WHEN** an operator invokes the destructive reset operation
- **THEN** the database volume is removed
- **AND** the operator was warned that data will be lost
