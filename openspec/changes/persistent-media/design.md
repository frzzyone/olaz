# Design

## Context

Read in the code and measured on 2026-11-30:

- Photos viewed in chats land in `Caches/Olaz/media` (400 MB), opened documents, voice messages and many videos in `Caches/Olaz/files` (2 GB). Both are evicted.
- Zalo's client downloads new photos, files, GIFs, voice messages and videos when it stores the message (`enable_predownload_file`), into `ZaloDownloads/resource/<chat>/…`. Its built-in limits are 30 MB for files and 100 MB for videos; the server can change them. One of four new items was not downloaded.
- It deletes that copy with the message (`removeResourcesByMessage`, `removeResourcesByConvId`), so `ZaloDownloads` is not storage.
- The message databases have one row per message with `msgId`, `cliMsgId`, `msgType`, `sendDttm`; `Res.db` links a file message to the file's MD5. `SQLiteHost` runs in Olaz, so native code can list new media by id without the page and without reading content.
- The official client has `getMessagesByMsgIds(ids, conversation)`, which `resolveMedia` can use for messages that are not loaded.
- `local-media` shows a file from a folder for a message, by an index with one root.

## Goals / Non-Goals

**Goals:** what reaches this Mac stays; one folder a person can browse; few requests.
**Non-Goals:** see proposal.md. Also no daemon, no file watching, no database of contents.

## Decisions

1. **Copy what is there, fetch only the rest.** Every few minutes and on each trigger: list new media ids natively, take the file from `ZaloDownloads`, the caches or the local index, and ask the official downloader only for what is missing after five minutes. *Alternative:* download everything again: more requests for the same result.
2. **Listing is native and by id.** `SELECT msgId, cliMsgId, msgType, sendDttm, fromUid` since the last position, per chat whose database file changed. Reading goes through `SQLiteHost`'s read-only connections, never a second writer. *Alternative:* `media-store` pages: no voice messages, and they mark the chat active in Zalo's client.
3. **The official downloader for the rest.** `resolveMedia` finds messages with `getMessagesByMsgIds` when they are not loaded, and gains the kinds `file` and `voice`. For photos and videos no request is built by Olaz, which keeps it inside `reanalysis/wire-fingerprint.md`. Built instead: the message is looked up with `getMessageAsync(msgId, conversation)` of the official message cache, which leaves out deleted messages; files and voice messages are downloaded by `MediaLoader`, the path they take when the user opens them. An encrypted file is left alone.
4. **An index of its own beside the rescued one** (`<account>.kept.sqlite`, instead of a format 2 that replaces format 1): `meta`, `media(conv, id, kind, path, size, sha256)`, `items(conv, msg, cli, kind, date, mine, state, tries, reason, seen)`, `chats(conv, folder)`. The rescued index is never changed, so there is nothing to migrate back. Kept media is looked up first, then rescued.
5. **Writing.** `.<uuid>.part` in the target directory, copied (a clone on the same volume), synced, size and SHA-256 compared with the source, dated, marked as a download, then renamed with `RENAME_EXCL`; where the volume lacks that, the final name is created exclusively and removed again if the copy fails. Directories are opened with `openat` and `O_NOFOLLOW` from the folder's descriptor. The only files ever removed are those and Olaz's own `.part` files.
6. **Names.** `<chat name>/<yyyy-MM>/<yyyy-MM-dd HH.mm.ss> <me or them>[ document name] <short hash>.<ext>`. A chat folder's name is chosen once and stored; a second chat of that name gets a short hash. NFC, at most 200 bytes, no separators, control characters or leading dots. The hash is keyed, so it shows no ids.
7. **A marker** `.olaz-media.json` (version, random folder id, keyed account hash, key) identifies the folder. A folder without the right marker is written to only if it is empty and the user chose it.
8. **The user chooses the folder; nothing is assumed.** Suggested is `Zalo` in Google Drive, else in Nextcloud, else `~/Documents/Zalo`; in Google Drive in the first writable `~/Library/CloudStorage/GoogleDrive-*/My Drive` (its name is localized, so the writable root is looked for), else `~/Documents/Zalo`. Folders under `CloudStorage`, and Documents when iCloud Drive has it, are named as cloud folders in the explanation. Documents and cloud folders are behind a macOS permission: a refusal counts as "cannot be written". Google Drive's path holds the account's e-mail address, so it is never logged.
9. **Changing the folder** copies with the same writer from the old folder into the new one, then switches the index; until then the old one is used and new media waits. The old folder is left as it is. Pointing at a folder that has this account's marker only switches. *Alternative:* moving: a failure half way leaves two incomplete folders.
10. **Cloud folders that stream.** A file whose data is not on the Mac (`SF_DATALESS`) is never read to check it. It is read only to show or open it, off the main thread and with a time limit, after which the official client is asked. `RENAME_EXCL` may be missing there (decision 5's check: exclusive create). "Kept" means written to the folder; whether the cloud app has uploaded it is that app's to show.
11. **Bringing in rescued media** uses the same writer with the linked files as the source. The originals are not touched; the index prefers the new copy.
12. **Pacing**, in one place: 3 to 8 s between fetches, 300 per day, pause of 1 h doubling to 24 h on 401, 403 or 429. Guesses until seen live.
13. **Hidden chats** as in `account-isolation`; checked when queued and before writing.

## Risks / Trade-offs

- [Unusual downloads get the account restricted] → only what the client missed, through its own downloader, paced. Cannot be ruled out.
- [Recalled media stays] → by design; said before turning it on.
- [Reading Zalo's databases breaks with a new Zalo version] → a missing table or column shows as "not working"; opened media is still kept.
- [The 14 days are too long or too short] → items past the shelf life come back as expired and are not asked for again.
- [Copy on another volume doubles the space] → shown before turning it on; 5 GB reserve.
- [JPEG XL photos do not open everywhere] → original bytes are kept; macOS opens them.
- [Album ids] → unknown until seen live: the first task establishes them.

## Migration Plan

Off by default. Turning it on builds the new index and leaves the format 1 file in place; removing the feature returns to it. The folder stays usable without Olaz.

## Open Questions

- Pacing values, after a live week.

## Album ids (task 1.1, checked live on 2026-11-30)

Photos of an album reach the store as separate messages that share a `group_layout_id`, each with its own message id: 5 of 5 albums in the open chat, first photo included, and no `parentId#i` id among 4,220 items listed from 16 chats. Every photo of those albums was found in the index. The user saw rescued photos and videos back to 2024 in the shared media list.

## Rehearsed (2026-12-01)

With the real rescued index and message databases, into a scratch folder on the same volume: 21,666 entries in 75 s, none failed, 1,420 files of no message left where they are; changing the folder took 65 s. Checked independently: each of the 43,432 linked ids leads to the same bytes, both folders have the same names, no partial files. The first rehearsal found 41 entries whose message now has other ids; they are linked as well. Not rehearsed: a File Provider folder (6.3).

A change of folder also copies what was kept from a chat before it was hidden, because leaving it behind would lose it from the app; the confirmation says so for a cloud folder.


## Fetched live (2026-12-01)

The 28 items Zalo's client had not downloaded (26 photos, a video, a document; all received in groups, up to 13 days old): all kept in one round of under four minutes, no failure, no 401/403/429. The files match the hashes in the index, every photo decodes, the video and the document have the right type. No chat was opened.

Three mistakes were found only live, because the tests faked the parts concerned: the running call helper counted as a call; the adapter waited for an open chat (harmless, but not the cause it was taken for); the message cache is in a holder, and the holder was taken for the cache. A missing part is now named in the log. A round that finds no downloader still counts one fetch of the day: too many is the safe direction.

## Moved to Nextcloud (2026-12-01)

The user changed the folder to one in a File Provider folder (Nextcloud) in the app. All 21,698 files (18.3 GB) were compared afterwards, byte hashes against the index and against the old folder: all match, nothing extra, no partial file. The old folder is as it was. The upload is Nextcloud's: about two files a second at first, no errors. Not seen yet: a kept file whose data is only in the cloud.


## Review (2026-12-02, task 6.1)

An independent review of writing, names and hidden chats found six defects; four are fixed, each with a test seen failing first:

- Without an exclusive rename, the final name was created first and filled afterwards, so a crash could leave part of a file under it. Now the checked file gets the name by a hard link, and where links are missing too, by a rename after checking the name is free.
- Media opened just before a change of folder could be linked to a path in the new folder that holds nothing. What is kept during a change, or for a folder no longer in use, is no longer linked; opening it again keeps it.
- A chat whose name was not known yet (a round right after launch) got a folder named by its hash for good. Rounds now wait for the name; opened and rescued media still use the hash.
- Failed and expired items of a chat hidden later stayed in the index and in the counts. They are removed at the next round.

Listed, not fixed:

- A change of folder never completes while the old folder holds files whose data a cloud app removed: they are not read, so they count as failed, and the old folder stays in use. Settings says so. Fixing it means downloading them, which needs a decision on time and space.
- `.part` files left by a crash are not removed: `removeLeftovers` would have to list every chat and month folder, which takes long in a cloud folder. They are hidden files.
