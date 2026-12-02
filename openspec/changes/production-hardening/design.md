# Design

## Context

Findings come from five audits run on a frozen copy (2026-11-30). Each item is fixed only after a test shows it failing, or, where that needs a live account or a visible window, after the code path was traced and noted as unverified.

Upstream PR #21 fixes some of these. It is not merged: it removes the ALPS extension from the WebSocket hello, lets a second migration start after 60 seconds, and may keep deleted messages visible. Hunks may be reused, with credit, when they pass the same tests.

## Goals / Non-Goals

**Goals:** smallest fix at the shared function; one test per defect; no new dependency.

**Non-Goals:**

- **Header order.** It varies per launch on some paths. Whether the capture's listing is the real order is unknown, so none is imposed. (The User-Agent and Accept-Encoding of media requests, which were Go's defaults, are fixed.)
- **Auto-update, kill switch, crash reports, Intel build.** They need hosting, keys, or product decisions.
- **Archive hash pinning and runtime rollback.** Pinning needs the official archive's hash, and there is no official archive here. Rollback builds on it.

## Decisions

- **SQLite:** set `busy_timeout` first, and serialise connect and migration claims under one lock. A migration belongs to the page that claimed it and ends with that page, not with a timer.
- **Transfers:** completion means the end marker arrived. Cancellation is checked before a file is published.
- **Frame parser:** remember how far the buffer has been scanned.
- **Dead connections:** restart the helper on wake and on path change rather than sending HTTP/2 pings, which would change the wire.
- **Console log:** accept only lines our own scripts post with a marker that page text cannot produce.
- **Installer fallback:** a typed HTTP status, not message matching.
- **Protections:** text does not fail closed. If an update renames the check, failing closed would stop every message, and the official client and server still apply their own rules.
- **Single instance:** an advisory lock held for the process lifetime, so a crash releases it.

## Risks / Trade-offs

- **[A behaviour depends on the official renderer, which is not on this machine]** → manual tasks, and narrow changes around official calls.
- **[Restarting the helper on path change drops the realtime socket]** → the official client already reconnects. Debounced, and only after a usable path returns.
- **[Failing closed blocks a legitimate copy]** → the user sees a message and can retry.

## Known gaps

Found by the implementers or while merging, and not fixed by the tasks above:

- Keyboard and accessibility changes are checked by reading the source only (`AccessibilityTests`): icon-only buttons and menus need a label, and click targets that are not buttons need keyboard activation. Keyboard focus on chat media is checked by hand (5.5).
- The shared settings cache is partly fixed: writes are merged, reads can be stale.
- Phone sync has its own list of defects and no adapter tests.

## Independent review

Three reviewers who wrote none of this found, among others: migrations claimable by pages that had ended, a deletion that held up every other database, error texts in about ninety log lines, a sync start that lost its result, handshakes that could hold up all requests, uploads that fell back to the other network stack, and a CI step that could not pass under Xcode 27. Each was reproduced and fixed with a test that failed first, except the zCloud refresh and the second-launch message.

Not fixed: a GET or HEAD lost with the helper is still repeated. The licence of `bogdanfinn/fhttp` is missing upstream. Two zoom tests need an unlocked screen with the display on.

To verify with the official runtime: that its protection check is found (otherwise copy, forward and star are refused everywhere), and the hidden-chat key format (otherwise the conversation list stays empty while offline).
