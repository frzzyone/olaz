# Spec Delta

## Purpose

Defines which media is copied to the folder the user chose, how those copies are kept safe, and what the user sees of it.

## ADDED Requirements

### Requirement: Archiving is opt-in and explained
Nothing SHALL be archived until the user picks a folder and at least one chat, after being told that copies are unencrypted, include other people's media, and may be uploaded by whatever syncs that folder.

#### Scenario: Fresh install
- **WHEN** the user has never turned the archive on
- **THEN** nothing is downloaded or written for it

#### Scenario: Turned off
- **WHEN** the user turns the archive off
- **THEN** downloads for it stop, and every saved file stays

### Requirement: New media in chosen chats is saved
While Olaz runs and is signed in, each new photo, video and file in a chosen chat SHALL be saved to the folder without the user opening it.

#### Scenario: Received
- **WHEN** a photo, video or file arrives in a chosen chat
- **THEN** it is saved

#### Scenario: Sent by the user
- **WHEN** the user sends one from any of their devices
- **THEN** it is saved

#### Scenario: Other chats
- **WHEN** media arrives in a chat that was not chosen
- **THEN** nothing is downloaded or written for it

#### Scenario: Missed while closed
- **WHEN** media arrived while Olaz was closed, offline or the Mac was asleep
- **THEN** it is saved after the next connection if it is still available

### Requirement: Earlier media is caught up slowly
When a chat is chosen, its earlier media SHALL be saved from newest to oldest, at a limited rate, after new media, and SHALL stop once older media is no longer available.

#### Scenario: Rate
- **WHEN** a chat with thousands of earlier items is chosen
- **THEN** items are fetched one at a time with pauses and within a daily limit

#### Scenario: Reached the expired part
- **WHEN** a long run of consecutive items in a chat has expired
- **THEN** catch-up for that chat ends, and no more requests are made for older items

#### Scenario: Restart
- **WHEN** Olaz restarts during catch-up
- **THEN** it continues without fetching saved items again

#### Scenario: Server pushes back
- **WHEN** downloads are refused for rate or authorization
- **THEN** all archive downloads pause for a growing interval, and the user sees that they are paused

### Requirement: Hidden chats are never archived
Media of hidden chats SHALL NOT be archived. While the list of hidden chats is unknown, nothing SHALL be archived.

#### Scenario: Hidden later
- **WHEN** the user hides a chosen chat
- **THEN** archiving of it stops, and files already saved stay

#### Scenario: List unknown
- **WHEN** the hidden list of the current account has not been loaded
- **THEN** no archive download starts

### Requirement: Copies are only added
The archive SHALL NOT delete, replace or change a file in the folder.

#### Scenario: Recalled or deleted
- **WHEN** a message whose media was saved is recalled or deleted
- **THEN** the saved file stays

#### Scenario: Recalled before saving
- **WHEN** a message is recalled before its media was saved
- **THEN** its media is not saved

#### Scenario: Name already taken
- **WHEN** a different file already has the name
- **THEN** the new file gets another name, and the existing one is untouched

### Requirement: Only complete files appear
A file SHALL appear under its final name only when it is complete, and SHALL be recorded as saved only after that.

#### Scenario: Interrupted
- **WHEN** Olaz quits or crashes during a save
- **THEN** no partial file has a final name, and the item is tried again

#### Scenario: Cannot be decrypted
- **WHEN** encrypted media cannot be decrypted
- **THEN** nothing is written, and the item is listed as failed

### Requirement: Writes stay inside the chosen folder
Every path the archive writes SHALL be inside the chosen folder, whatever chat names, file names and links say.

#### Scenario: Hostile name
- **WHEN** a chat or file name holds separators, `..`, control characters, or is longer than a file name may be
- **THEN** a safe name inside the folder is used

#### Scenario: Link inside the folder
- **WHEN** a directory inside the folder is a symbolic link
- **THEN** nothing is written through it

#### Scenario: Web content
- **WHEN** web content asks for a file in the folder through the native bridge
- **THEN** the archive gives it no access beyond what it had before

### Requirement: A missing folder pauses the archive
When the folder is missing, is not the one that was set up, or cannot be written, archiving SHALL pause and say so, and SHALL NOT create another folder in its place.

#### Scenario: Drive not mounted
- **WHEN** the cloud app is not running and its folder is gone
- **THEN** archiving pauses, and continues when the folder is back

#### Scenario: Low disk space
- **WHEN** free space falls below the reserve
- **THEN** archiving pauses before filling the disk

### Requirement: Saved once
An item SHALL be saved once per account and folder, also after a restart, a resync or the loss of the archive's records.

#### Scenario: Resync
- **WHEN** a phone sync lists items that were saved before
- **THEN** they are not saved again

#### Scenario: Records lost
- **WHEN** the archive's records are lost but the folder is intact
- **THEN** the folder is recognized, and its files are not duplicated

#### Scenario: Offloaded by the cloud app
- **WHEN** the cloud app has removed the local data of a saved file
- **THEN** the file still counts as saved, and is not downloaded back to check it

### Requirement: Accounts are separate
Chosen chats, folder and records SHALL belong to one account. Signing out SHALL stop its downloads.

#### Scenario: Second account
- **WHEN** another account signs in
- **THEN** it archives nothing until it is set up, and does not write into the first account's part of the folder

### Requirement: Nothing is dropped silently
Every item that was considered SHALL end as saved, waiting, expired, too large or failed, with counts and reasons the user can see.

#### Scenario: Expired
- **WHEN** an item is no longer on the server
- **THEN** it is listed as expired, with its chat and date

#### Scenario: Retry
- **WHEN** an item failed for a temporary reason
- **THEN** it is tried again a limited number of times, and the user can retry it

#### Scenario: Cannot be listed
- **WHEN** the official client's media list is unavailable
- **THEN** the archive shows that it is not working, and not that it is up to date

### Requirement: The archive does not get in the way
Archive downloads SHALL yield to what the user opens, to sends, calls and a running phone sync.

#### Scenario: During a phone sync or call
- **WHEN** a phone sync or a call is running
- **THEN** no archive download starts

### Requirement: The archive leaves no content in logs
Logs SHALL NOT contain chat names, file names, paths in the folder, message ids or media addresses from the archive.

#### Scenario: Failure
- **WHEN** an item cannot be saved
- **THEN** the log has its kind and a reason code only

### Requirement: All chats is a deliberate choice
Archiving every chat SHALL be a separate choice that states how many chats it adds, and SHALL let the user leave chats out.

#### Scenario: New chat
- **WHEN** all chats is on and a new chat starts
- **THEN** it is archived unless it is hidden or left out

#### Scenario: Strangers
- **WHEN** all chats is on and media arrives from someone who is not a contact
- **THEN** it is not archived unless the user included that chat
