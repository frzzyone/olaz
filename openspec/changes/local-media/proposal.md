# Proposal

## Why

Zalo's servers drop old media, and phone sync carries only messages, so old photos, videos and files show as expired. Copies rescued from the phone are on the Mac, but outside the app.

## What Changes

- Olaz shows a message's photo, video, voice message or file from a local folder when an index links it, before asking any server.
- The index is a private per-account file. How it is made is outside the app.

## Capabilities

### New Capabilities

- `local-media`: showing media that is already on this Mac in its chat.

### Modified Capabilities

None.

## Impact

- Code: `LocalMedia`, `MediaLoader` (one more readable folder), `resolveMedia`, video posters, photo, video, voice and file views.
- Network: fewer requests, no new ones.
- `media-archive` can write the same index later, so archived files show up in chats as well.
- Out of scope: making the index, choosing the folder in the app, forwarding rescued media, and matching by anything but message ids.
