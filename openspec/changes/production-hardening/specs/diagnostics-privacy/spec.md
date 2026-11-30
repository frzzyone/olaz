# Spec Delta

## Purpose

Lets problems be diagnosed from the log on disk without it holding anything private or becoming a problem itself.

## ADDED Requirements

### Requirement: No private data on disk
The engine log SHALL NOT contain message text, names, phone numbers, tokens, cookies, URL paths or queries, or bridge argument values.

#### Scenario: Official console output
- **WHEN** official code logs an object, error or string that holds private data
- **THEN** only its level and script position are recorded

#### Scenario: Text that imitates a tag
- **WHEN** a message contains text that looks like one of Olaz's own log tags
- **THEN** it is not recorded

#### Scenario: Olaz's own diagnostics
- **WHEN** one of Olaz's adapters reports a diagnostic
- **THEN** it is recorded

### Requirement: The log is bounded
The log SHALL be limited in size within a run and SHALL NOT be written on the main thread.

#### Scenario: Long run
- **WHEN** the log reaches its limit
- **THEN** it rotates, and older lines are dropped

### Requirement: Logging cannot crash the app
A failed log write SHALL be ignored.

#### Scenario: Full disk
- **WHEN** the disk is full
- **THEN** the app keeps running
