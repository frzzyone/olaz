# Spec Delta

## Purpose

Defines how media that is already on this Mac is shown in its chat, and what it may never do.

## ADDED Requirements

### Requirement: Local media is shown in its chat
A photo, video, voice message or file that the account's index links to a message SHALL be shown or opened from the local folder, without a network request for it.

#### Scenario: Expired on the server
- **WHEN** a message's media is gone from Zalo's servers and a local copy is linked
- **THEN** the copy is shown in the chat, the viewer and the shared media list

#### Scenario: Copy missing or damaged
- **WHEN** the linked file is missing, or does not load and the user retries
- **THEN** the official client is asked as before

#### Scenario: No index
- **WHEN** there is no index, or it is damaged
- **THEN** everything works as without this feature

### Requirement: The folder is only read
Olaz SHALL NOT write, change or delete anything in the folder, and web content SHALL get no access to it.

#### Scenario: Retry
- **WHEN** the user retries a local copy that does not load
- **THEN** the copy stays

#### Scenario: Video preview
- **WHEN** a preview of a local video is made
- **THEN** it is kept in Olaz's caches

### Requirement: Links stay inside the folder
A link SHALL only be followed to a regular file inside the folder, after symbolic links are resolved.

#### Scenario: Path leads out
- **WHEN** a link holds `..`, an absolute path, or passes through a symbolic link that leads out
- **THEN** it is ignored

### Requirement: Accounts are separate
Local media SHALL be shown only for the account its index belongs to, and not after it signs out.

#### Scenario: Another account
- **WHEN** another account signs in, or an index names another account
- **THEN** none of the first account's local media is shown

### Requirement: Received files stay untrusted
Opening a local file SHALL follow the same rules as opening a downloaded one.

#### Scenario: Can run code
- **WHEN** the file or the name it is shown under could run code
- **THEN** it is shown in Finder and not opened
