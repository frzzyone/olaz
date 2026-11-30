# Spec Delta

## Purpose

Defines which media Olaz keeps permanently, where it is kept, and what keeps it safe.

## ADDED Requirements

### Requirement: Keeping media is the user's choice
Nothing SHALL be kept until the user turns it on, after being told where copies go, that they are not encrypted, and that they outlive deleted and recalled messages.

#### Scenario: Never turned on
- **WHEN** the user has not turned it on
- **THEN** no folder is created and nothing is fetched for it

#### Scenario: Cloud folder
- **WHEN** the chosen folder belongs to Google Drive, iCloud Drive or another cloud app
- **THEN** the user is told before turning it on that this service gets the files

#### Scenario: Turned off
- **WHEN** the user turns it off
- **THEN** nothing more is kept, and kept files stay and are still shown

### Requirement: New media is kept
Each photo, video, voice message and file that arrives or is sent in a chat that is not hidden SHALL be kept without being opened.

#### Scenario: Already downloaded
- **WHEN** Zalo's client has downloaded the item
- **THEN** that file is kept, and nothing is downloaded again

#### Scenario: Not downloaded
- **WHEN** Zalo's client has not downloaded it within a few minutes
- **THEN** it is fetched with Zalo's own downloader

#### Scenario: Sent from the phone
- **WHEN** the user sends media from another device
- **THEN** it is kept

#### Scenario: Album
- **WHEN** a message holds several photos
- **THEN** each photo is kept and shown in its place

### Requirement: Opened media is kept
Media the user opens SHALL be kept, whatever its age, so that nothing the user opened is only in a cache.

#### Scenario: Old document
- **WHEN** the user opens a document that is still on the server
- **THEN** it is kept

### Requirement: Missed media is caught up
After launch, reconnection, wake and a phone sync, media of the last 14 days that is not kept SHALL be fetched, newest first.

#### Scenario: Closed for some days
- **WHEN** media arrived while Olaz was closed
- **THEN** it is kept if Zalo still has it

#### Scenario: Gone
- **WHEN** Zalo's client reports an item as expired
- **THEN** it is recorded as expired and not asked for again

#### Scenario: Temporary failure
- **WHEN** an item fails for another reason
- **THEN** it is tried again later, at most three times in all

### Requirement: Fetching is gentle
Items SHALL be fetched one at a time with pauses and a daily limit, and not while a call or a phone sync runs.

#### Scenario: Pushed back
- **WHEN** the server refuses for rate or authorization
- **THEN** fetching stops for at least an hour, and longer each time it happens again

### Requirement: Hidden chats are left out
Media of hidden chats SHALL NOT be kept. While the hidden list of the account is unknown, nothing SHALL be kept.

#### Scenario: Hidden while queued
- **WHEN** a chat is hidden after an item was queued and before it is written
- **THEN** the item is not written

#### Scenario: Opened in a hidden chat
- **WHEN** the user opens media in a hidden chat
- **THEN** it is not kept

### Requirement: The folder can be read without Olaz
Files SHALL be arranged by chat and month, with the date, the sender's side and the original name of a document, and open with the usual apps.

#### Scenario: Photo
- **WHEN** a photo is kept
- **THEN** its extension fits its content, and its file date is the message's

#### Scenario: Renamed chat
- **WHEN** a chat is renamed
- **THEN** it keeps its folder

#### Scenario: Same names
- **WHEN** two chats have the same name
- **THEN** they have different folders

### Requirement: Files are only added
Olaz SHALL NOT delete, replace or change a file in the folder.

#### Scenario: Message deleted or recalled
- **WHEN** the message of a kept item is deleted or recalled, or Zalo's client deletes its own copy
- **THEN** the kept file stays

#### Scenario: Name taken
- **WHEN** another file has the name
- **THEN** the new file gets another name

#### Scenario: Sign-out
- **WHEN** the user signs out
- **THEN** the files stay

### Requirement: Only complete files appear
A file SHALL get its final name, and be linked to its message, only when it is complete and its content was checked against the source.

#### Scenario: Crash
- **WHEN** Olaz or the Mac stops during a copy
- **THEN** no partial file has a final name, and the item is kept on the next run

### Requirement: Writes stay in the folder
Every path SHALL be inside the folder, whatever names say and whatever links the folder holds. Web content SHALL get no access to it.

#### Scenario: Hostile name
- **WHEN** a chat or file name holds separators, `..`, control characters or is too long
- **THEN** a safe name inside the folder is used

#### Scenario: Linked directory
- **WHEN** a directory in the folder is a symbolic link
- **THEN** nothing is written through it

#### Scenario: Received program
- **WHEN** a file from someone else is kept
- **THEN** macOS treats it as a download, and Olaz opens it only as it would a download

### Requirement: A missing folder stops keeping
When the folder is missing, is another folder, or cannot be written, or free space is below 5 GB, keeping SHALL pause and say so. No folder SHALL be created in its place.

#### Scenario: Drive not mounted
- **WHEN** the folder comes back
- **THEN** keeping continues, and what was missed is caught up

#### Scenario: Permission refused
- **WHEN** macOS does not allow Olaz into the folder
- **THEN** keeping pauses, the user is told where to allow it, and the rest of the app works

#### Scenario: Offloaded
- **WHEN** a cloud app has removed the local data of a kept file
- **THEN** it still counts as kept, and is not fetched again

### Requirement: The folder is chosen and can be changed
The user SHALL choose the folder when turning this on, and SHALL be able to change it at any time without losing media or its place in the chats.

#### Scenario: Suggestion
- **WHEN** the user turns it on and Google Drive is installed
- **THEN** a folder in Google Drive is suggested, and any other can be chosen

#### Scenario: Changed to another folder
- **WHEN** the user chooses an empty folder and confirms
- **THEN** all kept media is copied there and then shown from there, and the old folder is left as it is

#### Scenario: Change interrupted
- **WHEN** the copy stops, fails or is cancelled
- **THEN** the old folder stays in use, and starting again continues without duplicates

#### Scenario: Not enough space
- **WHEN** the new place has too little space
- **THEN** the change is refused before anything is copied

### Requirement: Streamed cloud files work
Kept media whose data the cloud app has removed from the Mac SHALL still count as kept, and SHALL be shown when the cloud app provides it.

#### Scenario: Shown again
- **WHEN** the user opens a chat with such a file and the cloud app is online
- **THEN** it is shown, and the app stays responsive meanwhile

#### Scenario: Cloud not available
- **WHEN** the cloud app does not provide it in time
- **THEN** the official client is asked, and the kept file is untouched

### Requirement: The folder can be moved
The user SHALL be able to point Olaz at the folder's new place, and kept media SHALL be shown from there.

#### Scenario: Moved in Finder
- **WHEN** the user moves the folder and chooses its new place
- **THEN** everything is shown again, without copying or fetching

#### Scenario: Wrong folder
- **WHEN** the chosen folder is not this account's media folder and is not empty
- **THEN** it is refused, and nothing is written into it

### Requirement: Rescued media can be brought in
Media linked by an existing index SHALL keep showing, and SHALL be copied into the folder when the user asks, without changing the originals.

#### Scenario: Interrupted
- **WHEN** bringing in is interrupted and started again
- **THEN** it continues without duplicates

#### Scenario: Not linked
- **WHEN** a rescued file belongs to no message
- **THEN** it is left where it is, and the count is shown

### Requirement: Accounts are separate
Folder, choices and records SHALL belong to one account, and work SHALL stop when it signs out.

#### Scenario: Second account
- **WHEN** another account signs in
- **THEN** nothing is kept or shown for it until it is set up

### Requirement: Nothing is dropped silently
The user SHALL see how many items are kept, waiting, expired and failed, and be able to retry what failed.

#### Scenario: Cannot look
- **WHEN** new messages cannot be listed or the official downloader is not found
- **THEN** it is shown as not working, and not as up to date

### Requirement: Nothing personal in logs
Logs SHALL NOT hold chat or file names, paths in the folder, message ids or addresses of media.

#### Scenario: Failure
- **WHEN** an item cannot be kept
- **THEN** the log has its kind and a reason code only
