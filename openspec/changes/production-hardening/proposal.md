# Proposal

## Why

Five independent audits of `harden-native-bridge` found defects that ordinary use at scale will hit: login and history broken by SQLite races, truncated downloads kept as complete files, one large response freezing all networking, a stranger's message able to crash the renderer or launch a local app, one account's data visible to the next, and private text written to the log. Most were reproduced.

## What Changes

- Message database: opening, migrating and closing no longer race, and an abandoned migration no longer blocks login.
- Network: incomplete transfers are never kept, one large or stalled connection no longer stops the others, and the helper exits with Olaz.
- Message content: bounded placeholder expansion, only safe link schemes, no crash on mention deletion or hostile counts, protections fail closed.
- Accounts: logout clears everything the account showed, and hidden chats belong to the current account only.
- Sending: a stuck send no longer blocks later ones, and drafts survive switching conversations.
- Diagnostics: no message text, tokens or URL paths on disk, a size cap, and a full disk no longer crashes the app.
- Runtime: damaged archives are errors rather than crashes, only a pinned installer that is really gone may be replaced, and every official helper is verified before it runs.
- Release: no release without the fingerprint helper, licences are bundled, and CI builds and tests each change.

## Capabilities

### New Capabilities

- `message-store`: how the message database behaves under concurrency, failure and shutdown.
- `network-transport`: completeness, isolation and lifetime of native transfers and the helper.
- `untrusted-content`: what content from other people may cause.
- `account-isolation`: what one account may see of another, and what happens to unsent messages.
- `diagnostics-privacy`: what may be written to disk for diagnosis.
- `runtime-integrity`: how the official runtime and Olaz releases are checked.

### Modified Capabilities

None.

## Impact

- Code: `SQLiteHost`, `EngineLog`, `ZaloPlatform`, `ZaloMainProcess`, `ZaloEngine`, network and media code, host scripts, message views, installer, build scripts, the Go helper, a new CI workflow.
- Wire: request headers, their order and the TLS hello must not change. Known existing differences from the capture are out of scope (see design.md).
- Out of scope: app auto-update, crash reporting, an Intel build, Web Push, `app.asar` hash pinning, runtime rollback.
