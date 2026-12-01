# Spec Delta

## Purpose

Ensures that the official runtime is intact before use and that an Olaz release contains everything it should.

## ADDED Requirements

### Requirement: A damaged archive is an error
Reading any archive SHALL end in content or an error, never a crash, and SHALL NOT read outside the archive.

#### Scenario: Bad bounds
- **WHEN** an entry's offset or size is negative, too large, fractional or missing
- **THEN** the entry is not served

#### Scenario: Escaping name
- **WHEN** an entry's name is empty, `.`, `..` or contains a slash, or the entry is stored outside the archive
- **THEN** it is not served

### Requirement: Only a missing installer is replaced
The installer offered by Zalo's site SHALL stand in for the pinned one only when the server says the pinned one is gone (404 or 410).

#### Scenario: Checksum mismatch, server error or no network
- **WHEN** the pinned installer fails for any other reason
- **THEN** installation fails with that reason

### Requirement: Installation does not hang
Output from system tools SHALL NOT block installation.

#### Scenario: Tool prints a lot
- **WHEN** a tool writes more than a pipe holds
- **THEN** installation continues

### Requirement: Official helpers are verified before they run
Each official helper SHALL pass the publisher's signature check every time it is started.

#### Scenario: Replaced capture tool
- **WHEN** the screenshot tool is not validly signed by its publisher
- **THEN** it is not started

### Requirement: One running copy per user
A second copy of Olaz SHALL NOT use the same data at the same time.

#### Scenario: Second launch
- **WHEN** Olaz is started while it is already running
- **THEN** the running copy comes forward and the new one exits

### Requirement: Releases are complete
A release build SHALL fail unless the helper was built from the current source for every supported architecture, the version is given, and the tree is clean. The app SHALL contain its licence and third-party notices.

#### Scenario: Go missing
- **WHEN** a release is built without Go, or with a stale helper in place
- **THEN** the build fails

### Requirement: Changes are tested automatically
Every pull request SHALL be built and tested without secrets and without contacting Zalo, VNG or any live account.

#### Scenario: Pull request
- **WHEN** a pull request is opened
- **THEN** Swift and Go are built and tested, and scripts are checked
