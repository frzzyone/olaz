# Design

## Context

The message list is a SwiftUI `LazyVStack`. Row heights above the screen are estimates, so inserting rows there moves the view unless the position is restored. A 12-flick simulation (made-up rows, 16 s, pages of 15 and 50, 100 and 500 ms latency) compared:

| | stuck at the top | shifts while moving | shift after settling |
|---|---|---|---|
| today: 120 pt, 250 ms wait, row snapped to the top | 0.7–1.6 s | up to a screen | up to 480 pt |
| three screens ahead, row snapped to the top | 0 | loses its place | – |
| three screens ahead, exact offset | 0 | up to 370 pt | 0 |
| three screens ahead, exact offset, inserted at a pause | 0 | 0 | 0 |

The simulation moves the scroll view directly. Trackpad momentum, real rows and images are judged by hand (1.5). It also saw a landing take a few frames to settle.

The hosted test of the real list found two things the simulation could not: `scrollTo` goes by the height between the bars above and below the list, and rows that left the screen keep reporting their last place, so only rows the scroll view calls visible are used.

## Decisions

1. **Hold the page, do not hold the request.** A request remembers the first shown message; messages older than it stay out of the list until the view is idle or at the top. Only then: an unasked-for prepend is shown at once, as today.
2. **Exact offset.** The first row whose top is on screen is put back with `scrollTo(id, anchor:)` and an anchor computed from its offset and height. Without such a row, the previous restore is used.
3. **The wide band only away from the bottom**, and the old 120 points and wait near it, so opening a chat requests nothing new.
4. **No arming.** One request in flight replaces it: with a wide band a page of 15 never moves the reader out of it. Five pages without any scrolling is the limit that stops a runaway.
5. **The official loader is waited for**, instead of dropping the request and showing a spinner for six seconds.
6. **Show in chat** uses the official `jumpToMessage` with `loadBottomMessagesForConversation`. Its details are settled in 2.1 before code.

## Risks

- [Pages the reader never reaches] → at most eight screens and five waiting pages, one at a time, only after scrolling.
- [A jump leaves a gap between two loaded ranges] → the list never shows two ranges as one (2.2).

## Measured

2026-12-01, live: a page of 50 took 0.54 to 0.93 s (median 0.70, 6 pages). The user: smoother, "unless I scroll really fast". Hence eight screens instead of three, pages that wait while the next is requested (at most five), and posting a page as soon as the official loader returns.

## Show in chat: facts (2.1)

Read in the official client 26.10 and then run live on 2026-12-01 in a group the user had opened, with a test build (counts, dates and timings only):

| step | result |
|---|---|
| jump version in force | 2 |
| `loader.jumpToMessage({msgId, cliMsgId, fromUid}, conv, {})` to a photo some months old | 143 ms; the chat's list is replaced by 36 messages, the target is the 18th; `isLastMsgShown` false |
| `_loadMoreMessageBottom(conv)` | 44 ms, 50 messages appended, in order, none twice |
| `_loadMoreMessages()` | 46 ms, 50 messages before |
| `getLastMessagesForConversation(conv, {forceGetLast: true})` | 17 ms, the 15 newest replace the list; `isLastMsgShown` true |

- `isJumpToMessageResult` stays true after the return, so it does not tell whether the list is away from the newest. The loader's own `isLastMsgShown` does.
- While away, new messages are not put into the list (the reducer only notes them), and a send replaces the list by the message sent and asks for a reload, which the official chat view does itself.
- A jump opens the chat it is for, past the PIN. Olaz therefore checks its own lock first, and leaves the chat again when it was closed meanwhile.
- A jump to a message that is not in the store asks the server. Olaz looks it up first and does not.
- Not run live: a direct chat, a message that is gone, a list of fewer than 15 messages (`isLastMsgShown` is always true there).

## Show in chat: decisions

7. **One load at a time per chat.** Older, newer, newest and jump wait for each other. Two at once would leave two ranges in one list with nothing to show for the gap.
8. **Away only after a jump.** The flag comes from the loader, but only for chats that were jumped in, so a wrong answer cannot stop auto-scroll or read marks elsewhere.
9. **Nothing is marked as read while away.** What is unread is not on screen.
10. **Sending returns to the newest**, and so does the button.

## Independent review (2026-12-01)

Ten findings, all handled before the first install: opening a chat did not wait for a page on its way; a list replaced by a jump that then failed was not known to be a window; a locked chat stayed open when there was no window (now the engine watches, whatever is selected); a reply lost its quote after the return; a load that never ended blocked the chat; one refused request ended the newer pages; a request answered from a list that was being replaced, or taken much later; the first photo of an album; a window that could be posted as the newest; unread and notifications while away. All 35 deliberate breaks of the final code are caught.

A jump that never ends is given up after 30 s as well (found after the first install).

Left: a load given up after 30 s that lands all the same would leave a gap; a chat that locks during a jump is open in the official client until the jump is over (checked every 100 ms).

## Used live (2026-12-01)

The user, in the release build: four jumps in two groups, all "shown", with pages loading in both directions (45 to 200 ms); the user: "seems work fine". Not seen in the log: a direct chat, the return to the newest, a sticker sent while away, a message that is gone, a load refused as busy. One switch to another chat straight from a jumped one needed the controller repair (1.5 s, then as usual); three other switches did not. Too few to tell whether the jump has to do with it.

