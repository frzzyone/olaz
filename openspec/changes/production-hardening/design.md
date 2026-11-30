# Design

## Context

Findings come from five audits run on a frozen copy (2026-11-30). Each item is fixed only after a test shows it failing, or, where that needs a live account or a visible window, after the code path was traced and noted as unverified.

Upstream PR #21 fixes some of these. It is not merged: it removes the ALPS extension from the WebSocket hello, lets a second migration start after 60 seconds, and may keep deleted messages visible. Hunks may be reused, with credit, when they pass the same tests.

## Goals / Non-Goals

**Goals:** smallest fix at the shared function; one test per defect; no new dependency.

**Non-Goals:**

- **Existing wire differences.** Media requests send `User-Agent: Go-http-client/1.1` and Go's `Accept-Encoding`, and header order varies per launch. Both differ from `wire-fingerprint.md`. Changing them changes what Zalo sees, so it is the owner's decision.
- **Auto-update, kill switch, crash reports, Intel build.** They need hosting, keys, or product decisions.
- **Archive hash pinning and runtime rollback.** Pinning needs the official archive's hash, and there is no official archive here. Rollback builds on it.

## Decisions

- **SQLite:** set `busy_timeout` first, and serialise connect and migration claims under one lock. A migration belongs to the page that claimed it and ends with that page, not with a timer.
- **Transfers:** completion means the end marker arrived. Cancellation is checked before a file is published.
- **Frame parser:** remember how far the buffer has been scanned.
- **Dead connections:** restart the helper on wake and on path change rather than sending HTTP/2 pings, which would change the wire.
- **Console log:** accept only lines our own scripts post with a marker that page text cannot produce.
- **Installer fallback:** a typed HTTP status, not message matching.
- **Single instance:** an advisory lock held for the process lifetime, so a crash releases it.

## Risks / Trade-offs

- **[A behaviour depends on the official renderer, which is not on this machine]** → manual tasks, and narrow changes around official calls.
- **[Restarting the helper on path change drops the realtime socket]** → the official client already reconnects. Debounced, and only after a usable path returns.
- **[Failing closed blocks a legitimate copy]** → the user sees a message and can retry.

## Known gaps

Found by the implementers or while merging, and not fixed by the tasks above:

- Page requests without a timeout end after 60 seconds in total, even while data is arriving. Only uploads got more time.
- A helper that answers at first and stops answering later is not detected.
- Text sends and 1-to-1 reminders do not refuse when the protection check is missing (task 4.4 stays open).
- Keyboard and accessibility changes are checked by reading the source only (task 4.9 stays open).
- The shared settings cache is partly fixed: writes are merged, reads can be stale.
- Phone sync has its own list of defects and no adapter tests.
