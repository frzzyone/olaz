# Tasks

Each test must be seen failing before its implementation, and the tests for paths, writing and hidden chats must each fail under a deliberate break.

## 1. Source

- [ ] 1.1 `resolveMedia` kind `file` through the official downloader. Verify: adapter tests with fake modules for plain, encrypted, Zalo Cloud, expired and missing; the file bubble's own path is unchanged
- [ ] 1.2 Raw items of the archive's pages available to `resolveMedia` without evicting the chat's. Verify: adapter test over more than four chats and 600 items
- [ ] 1.3 Incremental listing (new until a recorded page, then a catch-up cursor). Verify: tests for duplicates, an unavailable service, a timeout and no progress

## 2. Writing

- [ ] 2.1 Names and directories. Verify: table tests for separators, `..`, control characters, Unicode forms, case, length and empty names; the same item always gets the same name
- [ ] 2.2 Confined, exclusive, atomic writes. Verify: tests with symbolic links at each level, an existing name, a crash between each step (child process), a full disk and a volume without exclusive rename
- [ ] 2.3 Marker and folder states. Verify: tests for missing, different, read-only, moved and returned folders, and that none is ever created
- [ ] 2.4 Records. Verify: tests for restart, lost records, resync, an offloaded (dataless) file and two accounts

## 3. Queue

- [ ] 3.1 Order, pacing, daily limit and end of catch-up, with an injected clock. Verify: tests that count downloads per simulated hour and day, and after consecutive expired items
- [ ] 3.2 Retry, back-off and pause for calls, phone sync, offline and low disk. Verify: tests for each
- [ ] 3.3 Hidden chats and unknown list, checked when queued and before writing. Verify: tests including a chat hidden between the two
- [ ] 3.4 Triggers: last message, launch, reconnect, wake, end of sync; recall before saving. Verify: engine tests, and no download with the archive off
- [ ] 3.5 Logout and account switch. Verify: extend the test that lists the engine's account state after logout

## 4. Interface

- [ ] 4.1 Settings tab: explanation, folder, chats, pause, status. Verify: state tests, and VoiceOver labels on every control
- [ ] 4.2 "Archive this chat" in the chat menu, absent for hidden chats. Verify: state tests
- [ ] 4.3 List of what was not saved, with reason and retry. Verify: state tests, including "media list unavailable" not shown as up to date
- [ ] 4.4 Log privacy. Verify: extend the test that runs the paths with marked names and searches the log
- [ ] 4.5 README section with the limits. Verify: review against the spec

## 5. Integration

- [ ] 5.1 Full suite, CI, and an independent review of writing, paths and hidden chats. Verify: findings resolved or listed
- [ ] 5.2 Wire check: an archive download and the same item opened by hand are the same request. Verify: comparison against a local server
- [ ] 5.3 (manual) Two chosen chats into a plain local folder for one day: photo, video, document, own sends, a recall, sleep and wake. Verify: the files open and the status adds up
- [ ] 5.4 (manual) Google Drive folder: mirrored, offloaded and with the Drive app quit. Verify: no duplicate, no new folder, and it resumes
- [ ] 5.5 (manual) One week on chosen chats. Verify: no security warning from Zalo, and pacing values reviewed

## 6. All chats

Start only after 5.3 to 5.5 have passed.

- [ ] 6.1 All chats with exclusions and strangers left out. Verify: tests for a new chat, an excluded chat, a stranger and a hidden chat
- [ ] 6.2 Confirmation that states the number of chats. Verify: state tests
- [ ] 6.3 (manual) One day with all chats on. Verify: as 5.3

## Workflow follow-up

- A second destination (Nextcloud next to Google Drive), and importing media rescued from the phone, are separate changes.
