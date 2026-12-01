# Tasks

Each test must be seen failing first. Writing, names, hidden chats and accounts also need deliberate breaks.

## 1. Facts

- [x] 1.1 (manual) In the live app: which ids album photos have in the chat, and whether rescued album photos show. Verify: recorded in design.md

## 2. Store

- [x] 2.1 Names and directories. Verify: table tests (separators, `..`, control characters, Unicode forms, case, length, equal names, renamed chat)
- [x] 2.2 Writer. Verify: tests with links at each level, taken names, a kill between steps, a full disk and another volume
- [ ] 2.3 Marker and folder states (missing, other, read-only, refused, moved, offloaded, low space). Verify: tests, and that no folder is ever created in place of a missing one
- [x] 2.4 Index of what is kept, beside the rescued one. Verify: accounts, damage, restart, and the `local-media` tests unchanged

- [ ] 2.5 Changing the folder. Verify: tests for interruption, cancel, too little space, a folder with the right and with another marker, and that the old folder is unchanged
- [ ] 2.6 Streamed files: reading with a time limit, off the main thread, never to check. Verify: tests with a file that blocks on reading

## 3. Sources

- [x] 3.1 Native listing of new media ids. Verify: tests on generated databases, including a missing column, a busy database and a chat deleted meanwhile
- [x] 3.2 Taking what is already there (`ZaloDownloads`, caches, index). Verify: tests that count downloads: none
- [ ] 3.3 `resolveMedia` for unloaded messages, files and voice. Verify: adapter tests with fake services (plain, encrypted, Zalo Cloud, expired, missing service)
- [ ] 3.4 Opened media is kept. Verify: tests for photo, video, voice and file, and that a hidden chat's is not

## 4. Runner

- [ ] 4.1 Triggers, order, pacing, limit, retry and back-off with an injected clock. Verify: tests that count requests
- [ ] 4.2 Pauses for calls, phone sync, offline, and the folder states. Verify: tests
- [x] 4.3 Hidden chats, when queued and before writing. Verify: tests
- [x] 4.4 Sign-out and second account. Verify: extended account reset test

## 5. Interface

- [ ] 5.1 Settings tab: explanation, folder with suggestion and change, on/off, counts, retry, choose a moved folder. Verify: state tests, and labels on every control
- [ ] 5.2 Bringing in rescued media, with progress and counts. Verify: tests for interruption, duplicates and unlinked files
- [ ] 5.3 Log privacy and README. Verify: log test with marked names; review against the spec

## 6. Integration

- [ ] 6.1 Full suite, CI and an independent review of writing, names and hidden chats. Verify: findings resolved or listed
- [ ] 6.2 (manual) One day: photo, album, video, voice, document, own sends, a recall and a deletion, closed for a while. Verify: files open, show in the chat, and the counts add up
- [ ] 6.3 (manual) Google Drive, streamed and mirrored: bring in the rescued media, let Drive remove local data, quit Drive, then change the folder and change it back. Verify: everything still shows, no duplicates
- [ ] 6.4 (manual) One week. Verify: no warning from Zalo; pacing reviewed
