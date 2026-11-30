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
