# Spec Delta

## Purpose

Defines what the user sees and controls while message history is transferred from the phone, and what keeps that transfer safe.

## ADDED Requirements

### Requirement: A hidden sync stays visible and controllable
Hiding a running sync SHALL keep its progress visible and let the user show or cancel it, without blocking the rest of the app.

#### Scenario: Hide
- **WHEN** the user hides a running sync
- **THEN** the window is usable, and the sidebar shows its progress

#### Scenario: Show again
- **WHEN** the user asks to show a hidden sync
- **THEN** its card returns

#### Scenario: Cancel while hidden
- **WHEN** the user cancels a hidden sync
- **THEN** the official sync is cancelled

#### Scenario: End while hidden
- **WHEN** a hidden sync finishes or fails
- **THEN** the result is shown

### Requirement: A network drop is not a failure
While the official sync waits for the network and is still running, it SHALL be shown as waiting, and no second sync SHALL be started.

#### Scenario: Network drops and returns
- **WHEN** the network drops during a sync and returns
- **THEN** the user sees that it waits for the network, and then its progress again

#### Scenario: No longer running
- **WHEN** the official sync waits for the network but is no longer running
- **THEN** it is shown as failed and can be retried

### Requirement: Every start has a visible outcome
A sync the user starts or retries SHALL end in a running, finished or failed state that is shown.

#### Scenario: Fails at once
- **WHEN** a start or retry fails before any progress is shown
- **THEN** the failure is shown

#### Scenario: Start rejected
- **WHEN** the official start call throws or rejects
- **THEN** a failure is shown

#### Scenario: Nothing happens
- **WHEN** nothing is running and nothing was reported 15 seconds after a start
- **THEN** a failure is shown

#### Scenario: Cancelled by the user
- **WHEN** the user cancels
- **THEN** nothing is shown as failed

### Requirement: Background syncs stay silent
Syncs the official client runs by itself SHALL show nothing, whether they succeed or fail.

#### Scenario: Silent failure
- **WHEN** a background sync fails
- **THEN** nothing is shown

### Requirement: The Mac stays awake
The Mac SHALL NOT go to idle sleep while a sync waits for the phone or transfers, and SHALL be allowed to afterwards.

#### Scenario: End of a sync
- **WHEN** a sync ends, fails, is cancelled, or the account signs out
- **THEN** idle sleep is allowed again

### Requirement: Quitting asks first
Quitting while a sync runs SHALL ask for confirmation.

#### Scenario: Quit
- **WHEN** the user quits during a sync
- **THEN** they can keep it running or quit

### Requirement: Failures say what to do
Known sync failures SHALL be described in words.

#### Scenario: Too many conversations failed
- **WHEN** the sync stops because too many conversations failed
- **THEN** the message says so instead of showing only a code

### Requirement: Sync is available whenever its services appear
The sync controls SHALL become available however late the official services appear, without frequent scanning.

#### Scenario: Slow start
- **WHEN** the services appear ten minutes after the page
- **THEN** sync becomes available

### Requirement: A deleted database is reopened with its schema
After one page deletes a database, another page's next statement SHALL run on a database with its schema.

#### Scenario: Reset by another page
- **WHEN** a page uses a database that another page has deleted
- **THEN** it is opened and migrated again before the statement runs

### Requirement: A restarted worker gets its own database channel
When a script ends, its database channels SHALL be forgotten, so that the next script of the same name gets its own.

#### Scenario: Worker restarted during a sync
- **WHEN** a sync worker ends and another starts under the same name
- **THEN** the new worker receives a channel and its statements are answered

#### Scenario: Worker ends during a schema upgrade
- **WHEN** a worker ends before answering a schema upgrade request
- **THEN** the next worker is asked to run it without waiting for a timeout
