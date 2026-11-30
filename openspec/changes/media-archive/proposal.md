# Proposal

> Superseded by `persistent-media`. Not to be implemented.

## Why

Zalo keeps photos, videos and files on its servers for a limited time, and phone sync appears to carry messages but not files. In the first live sync every photo and video preview Olaz looked up was already gone (HTTP 404, marked expired by the official rule), so the phone may hold the only copy. Olaz can save a file only while it still exists, and today it does so only when the user opens it.

## What Changes

- An opt-in archive saves photos, videos and files from chosen chats to a folder the user picks, while they are still available.
- The folder can be inside Google Drive, Nextcloud or any synced or local folder. Olaz does no cloud login and no upload.
- Files are only ever added: deleting or recalling a message, hiding a chat or turning the archive off removes nothing.
- A slow catch-up saves what is still available from before the archive was turned on.
- Settings show the chosen chats, progress, and what could not be saved and why.
- A second stage offers all chats. It ships only after chosen chats have worked on a live account.

## Capabilities

### New Capabilities

- `media-archive`: which media is copied to the user's folder, how the copies are kept safe, and what the user sees of it.

### Modified Capabilities

None.

## Impact

- Code: new native archive code and settings tab; `media-store-adapter.js` (listing for the archive), `chat-adapter.js` (files through the official downloader), chat context menu, account reset.
- Network: only the official client's own downloader, as when the user opens the item. More downloads than today, one at a time and rate limited. No new hosts.
- Privacy: the folder holds unencrypted copies of other people's media, possibly on a cloud service. The user is told before turning it on. Hidden chats are never archived.
- Dependencies: none new.
- Out of scope: media that exists only on the phone (a separate change), message text, voice messages and stickers (not in the official media list), a second destination at the same time (later), direct cloud APIs, encryption of the copies, showing archived files inside chats, and running while Olaz is closed.
