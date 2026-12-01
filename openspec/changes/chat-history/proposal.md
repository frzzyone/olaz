# Proposal

## Why

Scrolling back through a chat stops at the top again and again: the next page is requested 120 points from the top, after a fixed wait, and the view jumps when it lands. And from the shared media list, the viewer or a pinned message there is no way to the message in its chat unless it happens to be loaded.

## What Changes

- Older messages are requested ahead of the reader and inserted without moving what is on screen.
- "Show in chat" in the shared media list and the viewer, and for pinned messages that are not loaded, using the official client's jump.
- After a jump the chat loads in both directions, and one button returns to the newest messages.

## Capabilities

### New Capabilities

- `chat-history`: how a chat loads, keeps its place and goes to a given message.

### Modified Capabilities

None.

## Impact

- Code: `ChatView` (message list), `chat-adapter.js` (`loadMore`; later jump and newer pages), shared media list, viewer, pinned bar.
- Network: only the official loader, with the same requests as today. Some pages are requested that the reader does not reach: at most eight screens' worth, counting what waits, and none when a chat is merely opened.
- Out of scope: search results, and loading several pages in one request.
