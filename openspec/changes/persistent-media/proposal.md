# Proposal

## Why

Olaz has no permanent place for media. What the user views may be only in a size-limited cache, what Zalo's client downloads is deleted with its message, and Zalo's servers drop the rest after a time. Media should stay on the Mac and in its chat.

## What Changes

- One media folder with readable chat and month names, which the user chooses and can change at any time. Suggested: `Zalo` in Google Drive when it is installed, else `~/Documents/Zalo`. Off until the user turns it on.
- Every photo, video, voice message and file that arrives, is sent or is opened is kept there.
- What Zalo's client did not download, or the Mac missed while Olaz was closed, is fetched while it still exists.
- Kept media is shown in its chat from this folder (`local-media`).
- Media already linked (rescued from the phone) can be brought into the folder.
- The folder is only added to. It can sit in Google Drive, Nextcloud, iCloud Drive or on another disk; their own apps do the uploading.
- Replaces the proposed change `media-archive`, which is dropped.

## Capabilities

### New Capabilities

- `media-storage`: which media is kept, where, and what keeps it safe.

### Modified Capabilities

None. `local-media` is still an open change (its requirements are not changed here): its index gains a second folder and is written by the app.

## Impact

- Code: new media store, `LocalMedia` (index format 2), a small adapter for message lookup, one settings tab, hooks where files are opened.
- Network: only Zalo's own downloader, as when the user opens the item. Expected to be few requests: in the first live session Zalo's client had already saved 3 of 4 new items.
- Disk: on the same APFS volume a copy shares its blocks with the original.
- Privacy: unencrypted copies in a visible folder. Hidden chats are left out.
- Out of scope: cloud logins and uploads, a second folder, media older than the catch-up window (the phone rescue covers it), stickers and link previews, encryption, deleting anything.
