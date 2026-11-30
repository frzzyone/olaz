# Proposal

## Why

Olaz gives the hosted Zalo renderer file access, cookie-carrying network access, native storage and `shell.open`. Nothing checks which frame is asking, so any frame that loads inside the web view holds the same power ([upstream #1](https://github.com/qnguyen3/zalo-swift-re/issues/1), items 1, 2, 3 and part of 5). Upstream PR #21 fixes most of this but leaves the gaps listed in design.md, one of which still lets a foreign frame invoke the bridge.

## What Changes

- Native message handlers and the synchronous bridge endpoint answer only documents whose origin is exactly `zalo-app://local`.
- Host scripts run only in those documents. Other frames keep WebKit's own network APIs.
- The main frame navigates only to app pages. Subframes are limited to app, `https`, `about`, `blob` and `data`.
- The network bridge accepts only `http`, `https`, `ws` and `wss` URLs.
- File reads, `stat` and listings are confined to a fixed set of folders. `move` needs write access to its source, and a refused `move` or `copy` no longer deletes the destination.
- `shell.openPath` refuses anything that may run code and anything outside the readable folders.
- Web Inspector is off in release builds unless `OLAZ_INSPECT=1` is set.

Not breaking for users: the paths Olaz's own features use stay allowed. A renderer feature that reads outside them would now fail with `EACCES` or `ENOENT`.

## Capabilities

### New Capabilities

- `native-bridge-access`: which documents may reach native code, which navigations and URL schemes are allowed, and who may inspect the renderer.
- `renderer-file-access`: which paths the renderer may read, move, link, reveal and open.

### Modified Capabilities

None.

## Impact

- Code: `OfficialClientHost`, `ZaloBridge`, `NetworkProxy`, `FileSystemBridge`, `BridgeImplementation`, `ZaloPlatform`, `ZaloMainProcess`. The duplicated `mayExecute` in `MessageBubble` and `CloudSupport` is merged into one function.
- Wire: no request the renderer makes today changes, so the captured fingerprint is unaffected.
- Dependencies: none added.
- Credit: built on commit `61304d7` from upstream PR #21 (tientmit88, GPL-3.0). Overlaps with that PR if upstream merges it.
