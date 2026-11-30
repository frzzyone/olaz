# Design

## Context

See proposal.md for why. What exists today, read in the code on 2026-11-30:

- `window.__zaloMediaStore.page(convId, kind, cursor, limit)` lists a chat's photos and videos (`images`) and `files` from the official local media database, newest first with a cursor. It needs no open chat. It has no voice messages. `null` means "unavailable", not "empty".
- `window.__zaloChat.resolveMedia` fetches a photo or video through the official downloader, including E2EE decryption and the Zalo Cloud fallback, and reports expired by the official rule (`image.min_shelf_life_*`).
- Files do not go through it: the file bubble uses `MediaLoader.localFile(url)`, which has neither decryption nor the Zalo Cloud fallback.
- `item()` keeps the raw items of only the last four chats listed, 600 each.
- `DownloadManager` writes into `ZaloDownloads` only, inside `ZaloPlatform.writableRoots`.
- Olaz is not sandboxed, so it needs no security-scoped access to a user-picked folder.

## Goals / Non-Goals

**Goals:** complete copies of what is still available; no data loss in the folder; requests that look like a user opening items; a state the user can trust.

**Non-Goals:** see proposal.md. Also no background agent and no file watching.

## Decisions

1. **A folder, not a cloud API.** The user's Google Drive or Nextcloud app uploads. No OAuth, tokens, client ids or new hosts. *Alternative:* Drive API: one service only, and secrets to protect.
2. **The official downloader for everything.** `resolveMedia` gains kind `file`, calling `downloadWithMultiSrc('runByMsg', …)` as video does, so files get decryption and the Zalo Cloud fallback. The archive never builds a media request itself, which keeps it inside `reanalysis/wire-fingerprint.md`. *Alternative:* `MediaLoader.localFile`: would save ciphertext for encrypted files.
3. **The list is the truth, events are hints.** A changed last message in a chosen chat schedules a listing (debounced); so do launch, reconnect, wake and the end of a phone sync. Listing walks from the newest item until it meets a page whose items are all recorded. *Alternative:* acting on message events alone misses everything that arrives while closed.
4. **One native queue.** One download at a time. New media first, then catch-up. Starting values, in one place: 2 to 6 s between new items, 5 to 15 s between catch-up items, 400 catch-up items per day, end of a chat's catch-up after 30 consecutive expired items, three tries per item. 401, 403 and 429 pause everything: 15 min, doubling to 24 h. Values are guesses until seen live.
5. **Copy, do not move.** The official download stays in `ZaloDownloads`; the archive writes `.<uuid>.olaz-part` in the target directory, syncs it, compares size and SHA-256, then renames without replacing (`renamex_np` with `RENAME_EXCL`). Where the volume does not support that, an exclusive create of the final name is used, and removed if the copy fails: that file is the only one the archive ever deletes besides its own parts.
6. **Paths.** `<folder>/<account label>/<chat name> (<short hash>)/<yyyy-MM>/<yyyy-MM-dd HH.mm.ss> <short hash>[ original name].<ext>`. The hashes are keyed with a per-archive random key kept in the marker, so ids are not exposed and names are the same after the records are lost. Directories are opened with `openat` and `O_NOFOLLOW` from the folder's descriptor. Names are NFC, at most 200 bytes, without separators, control characters, or leading dots. The extension of a photo or video follows its content. A renamed chat keeps its first directory.
7. **A marker file identifies the folder.** `.olaz-archive.json` holds a version, the archive id and the key. Without a matching marker nothing is written, so an unmounted drive is never replaced by an ordinary folder. A bookmark follows a moved folder.
8. **Records in SQLite**, `Application Support/Olaz/archive/<account hash>.db`, outside the folder and outside every renderer root: item key, state, relative path, size, SHA-256, tries, reason. If lost, the deterministic name plus size decides "already saved" from directory entries alone, so an offloaded file is not fetched back.
9. **The renderer gets no access.** The folder is added to neither the readable nor the writable roots. Only native code writes there.
10. **Quarantine is kept.** The copies keep the quarantine attribute, and nothing is opened automatically. Original bytes are kept: some photos are JPEG XL, which Preview opens but a cloud preview may not.
11. **Hidden chats** come from the current account's record, as in `account-isolation`. Unknown means stop. It is checked when an item is queued and again right before it is written.
12. **Two stages.** "All chats" is built last, behind the live check of chosen chats.

## Risks / Trade-offs

- [Zalo restricts an account that downloads unusually much] → official downloader, one at a time, pauses, daily limit, back-off, catch-up ends at the expired part. Cannot be ruled out.
- [Someone recalls a message after its media was saved] → the copy stays by design. The explanation before turning it on says so.
- [Media of other people on a cloud service] → explained, opt-in per chat, hidden chats never. No encryption: a cloud folder would no longer be browsable.
- [Cloud app streams instead of mirroring] → writes may be slow or fail. Failures pause, nothing is recorded before the rename.
- [The local media list misses items] → the list is all the official panel shows too. The status says what was listed, not "everything".
- [Double disk use] → `ZaloDownloads` keeps its copy. A 5 GB reserve pauses the archive. On the same APFS volume the copy is a clone.
- [Expiry times are unknown] → the Mac must run often enough. Nothing can save what expired before.
- [Records and folder disagree, for example after the user deletes a copy] → records win: a deleted copy is not downloaded again unless the user asks.

## Migration Plan

New and off by default. Rollback: remove the feature; the folder and its files stay, and the records can be deleted.

## Open Questions

- The pacing values in decision 4: to be adjusted after the first live week.
- Whether JPEG XL photos should also get a JPEG copy for cloud previews.
