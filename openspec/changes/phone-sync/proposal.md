# Proposal

## Why

Phone to Mac sync works on the normal path, but when anything goes wrong the user is misled: hiding it removes every control, a dropped network looks like a failure and invites a second sync, and a start that fails at once shows nothing. The Mac may also sleep or quit mid-sync. The adapter that drives it has no tests.

## What Changes

- Hiding a sync keeps its progress and cancel in the sidebar.
- A network drop is shown as waiting, with no retry, while the sync is still running.
- Every start ends in a visible state: running, finished or failed.
- The Mac stays awake during a sync, and quitting asks first.
- A database deleted by one page is reopened with its schema by the other.
- The adapter keeps trying to install, scans less, and names the batch failure.

## Capabilities

### New Capabilities

- `phone-sync`: what the user sees and controls while message history comes from the phone, and what protects it.

### Modified Capabilities

None.

## Impact

- Code: `transfer-adapter.js`, `ZaloEngine+Transfer`, `MessageTransferState`, transfer and sidebar views, app delegate, `SQLiteHost` and `sqlite-host.js`.
- Official calls: the same ones as today, and fewer of them. No wire change.
- Out of scope: implementing the missing `sync2` file functions. Whether the official code calls them needs a live sync. Making them fail now could turn a working sync into a failed one, and calls to them are already logged by name.
