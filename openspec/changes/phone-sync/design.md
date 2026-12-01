# Design

## Context

Evidence and limits are in the investigation of 2026-11-30: the adapter was run against fake official services, because the official runtime is not on this machine. The fixes change how Olaz reacts, and make the same official calls.

## Goals / Non-Goals

**Goals:** adapter tests with a fake clock, and no new official calls.

**Non-Goals:** changing the official state machine, resuming a sync after quitting, the `sync2` file functions.

## Decisions

- **Hidden is a property, not an absence.** The adapter keeps posting state with `minimized: true`. Posting nothing is what removed the controls.
- **Waiting for the network is a stage of `transferring`.** A separate phase would need every switch in the UI, and cancel already works there.
- **One `launch` function** for start, retry and accept: it marks the run as the user's, catches throws and rejections, and checks after 15 seconds. A late rejection never replaces a result already shown or a user's cancel.
- **Generation per database.** `open` returns a number that changes on delete. `exec` sends it back, and a mismatch makes the page reopen and retry once. A delete between the check and the statement still fails that statement.
- **Idle sleep only.** Closing the lid still sleeps the Mac.
- **No error text in the log.** Official error messages are no longer written, only which step failed.

## Risks / Trade-offs

- **[`isSyncRunning` may be false while the official client waits for the network]** → shown as failed with retry, as today.
- **[A start that takes more than 15 seconds to report anything]** → shown as failed, and replaced as soon as progress arrives.
