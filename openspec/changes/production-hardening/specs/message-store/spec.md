# Spec Delta

## Purpose

Keeps the local message database usable and intact when pages open, migrate and close it concurrently or fail midway.

## ADDED Requirements

### Requirement: Concurrent opens succeed
Opening one database from several pages at once SHALL give all of them a working connection.

#### Scenario: Two pages at login
- **WHEN** two pages open the same new or existing database at the same time
- **THEN** both succeed, and neither sees a busy error

### Requirement: One page migrates a schema
At any time at most one page SHALL be told to migrate a given database.

#### Scenario: Two openers of an old schema
- **WHEN** two pages open a database that needs migration
- **THEN** one migrates and the other waits for it

#### Scenario: Slow migration
- **WHEN** a migration takes minutes
- **THEN** no second migrator is started while its page is alive

### Requirement: An abandoned migration does not block others
When the migrating page goes away, waiting opens SHALL continue and one of them SHALL be told to migrate.

#### Scenario: Migrating page dies
- **WHEN** the page that was migrating is closed, reloaded or crashes
- **THEN** the next open returns instead of waiting for ever

### Requirement: No statement runs on a closed connection
A statement SHALL run on an open connection or fail. A write racing a close SHALL be executed on a fresh connection or reported as failed.

#### Scenario: Statement racing logout
- **WHEN** a statement is issued while the database is being closed
- **THEN** it completes or returns an error, and memory is not misused

### Requirement: Text is stored whole
Text SHALL be read back exactly as written.

#### Scenario: Embedded NUL
- **WHEN** a value contains a NUL character
- **THEN** the characters after it are kept

### Requirement: Work of an ended page is settled
When a page ends, tasks it was doing for another page SHALL be answered as interrupted, and tasks it had asked for SHALL be aborted.

#### Scenario: Worker page crashes
- **WHEN** the hidden worker page crashes and reloads while the main page waits for a task
- **THEN** the main page is told that the task was interrupted

### Requirement: Unreadable settings are not replaced
A settings or secrets file that exists but cannot be read SHALL NOT be overwritten by a later partial update.

#### Scenario: Corrupt store
- **WHEN** one value is set in a store whose file is corrupt
- **THEN** the write fails and the file is unchanged

#### Scenario: Lost backend choice
- **WHEN** the storage choice file is missing but SQLite databases exist
- **THEN** SQLite stays in use
