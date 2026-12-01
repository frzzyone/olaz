# Spec Delta

## Purpose

Keeps each signed-in account's messages, hidden chats, banners and unsent text separate from the next one's.

## ADDED Requirements

### Requirement: Logout clears the account's state
Signing out, or being signed out, SHALL clear conversations, messages, contacts, drafts, typing, mutes, calls and transfers held in memory, and remove the account's banners.

#### Scenario: Second account
- **WHEN** another account signs in afterwards
- **THEN** it never sees or replies to the first account's content

### Requirement: Hidden chats belong to the current account
Hidden-chat data SHALL be read only from the current account's own record. While that record is unknown, no chat SHALL be shown as known to be visible.

#### Scenario: Only another account's record exists
- **WHEN** the store holds hidden-chat data for a different account only
- **THEN** it is ignored and the current account's list is fetched

### Requirement: A stuck send does not block others
A send that gets no answer SHALL stop delaying later sends within a bounded time, and its text SHALL NOT be lost silently.

#### Scenario: Send never settles
- **WHEN** one send does not settle
- **THEN** later sends go out within about a minute, and the stuck one is shown as failed or unconfirmed with its text kept

#### Scenario: Late settlement
- **WHEN** the stuck send settles after that
- **THEN** it does not change the state of a later send or reply

### Requirement: Drafts survive switching
Unsent text SHALL be kept per conversation while the account is signed in.

#### Scenario: Switch and return
- **WHEN** the user switches to another conversation and back
- **THEN** the unsent text is still there
