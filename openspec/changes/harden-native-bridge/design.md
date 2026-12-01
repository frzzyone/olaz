# Design

## Context

See proposal.md for motivation. Two facts shape the approach.

**Upstream already has a patch.** Commit `61304d7` (PR #21) is the security part of an 11-commit series. Its patch applies to `c81437e` without the rest. Without its `AsarArchive.swift` part it builds and passes all 437 tests.

**WebKit behavior was measured, not assumed** (macOS 26, throwaway WKWebView program, 2026-11-30):

| Document | Message `securityOrigin` | `self.origin` at document start | `Origin` on sync XHR | `Origin` on `no-cors` POST |
|---|---|---|---|---|
| main frame | `zalo-app://local` | `zalo-app://local` | `zalo-app://local` | absent |
| `srcdoc`, unsandboxed | `zalo-app://local` | `zalo-app://local` | `zalo-app://local` | absent |
| `about:blank`, `blob:` frame | `zalo-app://local` | `zalo-app://local` | not measured | not measured |
| sandboxed `srcdoc` | empty | `null` | `null` | **absent** |
| `data:` frame | empty | `null` | `null` | **absent** |
| `zalo-app://other` | `zalo-app://other` | `zalo-app://other` | `zalo-app://other` | absent |
| sandboxed frame inside an `https` page | empty | `null` | not measured | **absent** |

- WebKit does not enforce CORS for these requests. A foreign frame could read the response even without `Access-Control-Allow-Origin`, and a custom header caused no preflight. CORS headers cannot be the protection here.
- A top-level `https` page was blocked from reaching the scheme directly. A sandboxed frame inside it was not.
- `URLSession` returns the content of a `file://` URL. `performHTTP` falls back to it whenever the Go helper is missing.

### Gaps in `61304d7`

1. **Missing `Origin` is accepted** by `bridge-sync`. A sandboxed or `data:` frame can run any synchronous member with a `no-cors` POST, including `storeWrite`, `unlinkSync`, `renameSync` and `copySync`. Confirmed on the real `OfficialClientHost` with the PR's patch applied: handlers ran for both frames. Requiring the header stopped both, and the main frame's call still worked.
2. **`znet` takes any scheme**, so `file://` still reads any file through the URLSession fallback. No later commit in the PR fixes it.
3. **`move` and `copy` delete an existing destination before checking the source**, so a refused call still destroys data. The order is already like this today, but the new refusals make it easier to hit.
4. **`move` checks only that the source is readable**, although it removes the source.
5. **The whole per-user temp directory is readable**, including other apps' files.
6. **The main frame may navigate to `data:` or `blob:`.** Swift sends events to whatever document is in the main frame (in the hidden worker view, also the viewer key).
7. **`openPath` is not confined to folders**, and `mayExecute` is copied a third time.
8. **The legacy SwiftZalo folder is not readable.** A migrated message database still points at media there (`MediaLoader.legacyLocalRoots`), and `chat-adapter.js` asks the official `fileExists` about those paths. The media would look missing and be downloaded again.

## Goals / Non-Goals

**Goals:**

- Close gaps 1–8 with the smallest patch that stays easy to reconcile if upstream merges PR #21.
- Cover the trust boundary with automated tests that run in a real WKWebView.

**Non-Goals:**

- **Containing script injection in the main frame.** Such code has the app origin. File, shell and scheme limits reduce what it can do, but cannot remove its access to the session.
- **`app.asar` verification (issue item 4).** PR #21 stores the expected hash in the same user-writable folder, so a same-user process can replace both, and a false mismatch stops the app from starting. It deserves its own change.
- **Call channel key (item 6)** mirrors the official client.
- **Public logging in `JSRuntime` (part of item 5).** Only the standalone E2EE module uses it, not the live client.
- **Quarantine on renderer writes.** `openPath` will not launch them. A user double-clicking such a file in Finder is not covered.
- **Socket lifecycle changes** bundled into `61304d7`.

## Decisions

### Start from the upstream patch, minus two parts

Apply `61304d7` without `AsarArchive.swift` and without its two `closeAllSockets` calls, then fix the gaps on top. If committed, the base patch keeps its author and the fixes go in separate commits.

*Alternatives:* merging PR #21 whole brings in 11 commits of unrelated work. Writing it from scratch loses attribution and makes a later upstream merge harder.

### Gate on exact origin, once per handler

Put the origin comparison in a pure function. Check `message.frameInfo.securityOrigin` in each of the four handlers, and drop the PR's wrapper class that repeats the check. For `bridge-sync`, require `Origin == zalo-app://local`. Every legitimate caller uses a synchronous XHR from a page, which always carries it.

*Alternatives:* `isMainFrame` alone would break same-origin subframes. A per-launch token also works but adds a secret to manage, and `Origin` cannot be set by page script.

### Guard scripts with `self.origin`

Wrap each script in `if (self.origin === 'zalo-app://local') { … }`. It replaces the PR's walk up the frame tree and gave the right answer in all the rows above. Every host script is a single IIFE, so the block changes no bindings.

*Alternative:* `forMainFrameOnly: true` is simpler, but we have no runtime here to prove that the renderer never needs the shim in its own subframes.

### Decide navigation in a pure function

A static function maps (URL, is-main-frame, has-target-frame) to allow, cancel or open externally, so every row of the rule is unit-tested without loading pages. `about:blank` stays allowed in the main frame because `shutdown()` loads it.

### Check schemes where `znet` messages enter

Check before choosing a transport so both paths are covered. `network-shim.js` already sends only these four schemes, so real traffic does not change. A refused socket emits `error` then `close`, which the shim already handles.

### One path check on `ZaloPlatform`

`isWritable` and a new `isReadable` share the existing symlink-resolving check with different root lists. Readable roots are the writable roots plus `<temp>/olaz-screenshots`, `~/Library/Caches/Olaz`, the Zalo runtime folder and `MediaLoader.legacyLocalRoots`. The last one is read-only, as it already is for native media loading. The other temp folders Swift uses (`Olaz-parts`, `OlazNotifications`) are only touched by Swift.

Picked files are unaffected. They reach the page as WebKit `File`s through the open panel, not as paths.

### One `mayExecute`

The PR's `ShellOpenPolicy` is the strictest version, since it also checks symlink targets, real content type and the execute bit. Move it to its own file and have `MessageBubble` and `CloudSupport` call its type check, deleting both copies. The execute-bit check applies only to `openPath`, because cached downloads opened from the native views need no change.

### Found while implementing

- `bridge-error` log lines included file paths from error descriptions. They now record the error code only.
- `openPath` also refuses Finder aliases, whose target the folder check never sees.
- `getDiskUsage` answers for the startup volume when asked about a path outside the folders, so it does not reveal which paths exist.
- Replacing an item with itself or with its own child is a no-op or an error. Either would have deleted the source first.

### Found by an independent review

An adversarial review after the first version found holes that the tests and the mutation run had missed. Each now has a test that failed first: hard links out of read-only folders (introduced by this change), `..` after a symbolic link, `ATTACH` and `VACUUM INTO`, a folder moved onto its own descendant, app pages hosted by a foreign frame, and file types such as `.url` and `.mobileconfig`. The open-panel check has no automated test, because WebKit only opens the panel for a user gesture in a visible window.

## Risks / Trade-offs

- **[The renderer reads a path we did not list]** → It gets `EACCES` or `ENOENT`, and every refusal (message, sync call, navigation, scheme, file, open) is written to `engine.log` by name only, never with a path, URL or payload. The manual pass covers downloads, albums, stickers, cloud files and screenshots. Adding a root is a one-line change.
- **[`Origin` behavior differs on another macOS version]** → Sync calls would fail closed, and login would break visibly. The WKWebView test fails first. Minimum macOS is 26, and only this machine's version was measured.
- **[A headless run cannot host WKWebView]** → A spike showed that the real host loads frames and answers sync calls under `swift test` on this machine. Where that is not possible, the pure-function tests still cover the origin, navigation, scheme and path rules.
- **[External volumes where every file has an execute bit]** → `openPath` reveals instead of opening. Acceptable, since Downloads is normally on APFS.
- **[Upstream merges PR #21]** → Conflicts are limited to the files above, and the fixes are separate commits that can be offered upstream.
- **[No live account here]** → Login, sync, media and calls remain unverified until the manual tasks are done.

## Migration Plan

No data migration. Rollback is reverting the commits. Gap 1 is not fixed in the PR branch, so reporting it there is worth doing. It is a public thread and a working bypass, so that is the user's decision and is not part of this change. For the same reason this folder should not be pushed to the public fork before the fix.
