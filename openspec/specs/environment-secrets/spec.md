# environment-secrets

## Purpose

Keeps environment-specific credentials — the `authenticator` role password and the JWT signing secret — out of committed SQL by applying them to the database as a separate, idempotent, re-runnable step, so that rotating a secret never requires authoring a schema migration.

## Requirements

### Requirement: Secrets are applied separately from schema structure

Environment-specific secret values SHALL be applied to the database by a dedicated synchronization step that runs after migrations complete and before any service that depends on those secrets starts. Migrations SHALL own the structure that holds secrets; the synchronization step SHALL own the values.

#### Scenario: Ordering on a fresh database

- **WHEN** a fresh database is brought up
- **THEN** migrations create the `authenticator` role and the JWT configuration table first
- **AND** the secret synchronization step then sets the role password and stores the JWT signing secret
- **AND** PostgREST starts only after both have succeeded

#### Scenario: Secret values are read from environment configuration

- **WHEN** the synchronization step runs
- **THEN** it reads secret values from the environment configuration file, not from any committed SQL file

### Requirement: Secret synchronization is idempotent and independently runnable

The synchronization step SHALL be safe to run any number of times against a migrated database, producing the same end state, and SHALL be invocable on its own without restarting the database or re-running migrations.

#### Scenario: Repeated runs converge

- **WHEN** the synchronization step is run three times in a row with unchanged configuration
- **THEN** each run exits successfully
- **AND** the resulting role password and stored JWT secret are unchanged

#### Scenario: Standalone invocation

- **WHEN** an operator invokes secret synchronization while the stack is already running
- **THEN** the step completes without stopping the database or reapplying migrations

### Requirement: Secret rotation does not require a migration

Changing a secret SHALL be accomplished by editing environment configuration and re-running the synchronization step. No new migration file and no checksum change SHALL be involved.

#### Scenario: Rotating the authenticator password

- **WHEN** the authenticator password is changed in environment configuration and the synchronization step is run
- **THEN** the database role's password is updated
- **AND** PostgREST authenticates successfully after being restarted with the new value
- **AND** no migration file was added or modified

#### Scenario: Rotating the JWT signing secret

- **WHEN** the JWT signing secret is changed in environment configuration and the synchronization step is run
- **THEN** the value stored in the database is updated to match
- **AND** tokens minted after the rotation verify successfully once PostgREST is restarted with the new value
- **AND** no migration file was added or modified

### Requirement: Database-side and PostgREST-side JWT secrets stay consistent

The signing secret used by the database to mint tokens and the verification secret used by PostgREST SHALL originate from the same environment variable, so a single edit keeps both sides in agreement.

#### Scenario: Single source for both sides

- **WHEN** the JWT secret environment variable is set once
- **THEN** the synchronization step stores that value for token signing
- **AND** PostgREST is configured with the same value for token verification

#### Scenario: Missing secret fails fast

- **WHEN** a required secret environment variable is unset or empty
- **THEN** the synchronization step fails with an explicit error naming the missing variable
- **AND** no partial secret state is written

### Requirement: Secret values are never exposed through the API

Tables and functions holding secret material SHALL remain outside the PostgREST-exposed schemas and SHALL grant no access to `anon`, `app_user`, or `app_admin`.

#### Scenario: Secret store is unreachable over HTTP

- **WHEN** any authenticated or anonymous request attempts to read the JWT configuration through the API
- **THEN** the request fails and no secret value is returned

#### Scenario: Secret values absent from version control

- **WHEN** the repository is inspected
- **THEN** no committed SQL file contains a password, signing key, or token value

### Requirement: Real secret values are not tracked in version control

The environment configuration file holding real secret values SHALL be ignored by version control. A tracked example file SHALL document every required variable using placeholder values only. Secret values SHALL NOT appear in migrations, committed SQL, the build orchestration file, container orchestration literals, or the example configuration file.

#### Scenario: Live configuration is untracked

- **WHEN** the repository is inspected
- **THEN** the environment configuration file holding real values is ignored by version control
- **AND** no real credential value is present in any tracked file

#### Scenario: Example configuration documents every variable

- **WHEN** a developer reads the tracked example configuration
- **THEN** every variable the stack requires is listed
- **AND** secret-bearing variables carry obvious placeholder values rather than working credentials
- **AND** non-secret settings carry their real defaults

#### Scenario: Setting up from a clean clone

- **WHEN** a developer clones the repository, copies the example configuration, and supplies local secret values
- **THEN** the stack starts successfully

#### Scenario: Placeholder left unfilled fails loudly

- **WHEN** a developer starts the stack with a required secret still set to its placeholder or left unset
- **THEN** startup fails with an explicit error
- **AND** no partially configured stack is left serving traffic

#### Scenario: Previously exposed credentials are regenerated

- **WHEN** a credential has previously been committed to version control
- **THEN** the documented procedure requires generating a replacement value
- **AND** the replacement is applied through the secret synchronization step without a migration
