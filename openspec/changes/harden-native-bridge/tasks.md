# Tasks

Run tests with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`, unless `xcode-select` already points at Xcode 27.

## 1. Base patch

- [x] 1.1 Fetch `upstream pull/21/head` and confirm that commit `61304d7` is what design.md describes. Verify: its file list is the six files named there
- [x] 1.2 Apply its changes to `BridgeImplementation`, `FileSystemBridge`, `OfficialClientHost`, `ZaloBridge` and `ZaloMainProcess`, leaving out `AsarArchive` and both `closeAllSockets` additions. Verify: `git diff --stat` lists exactly those five files, and all 437 tests pass

## 2. Bridge origin

- [x] 2.1 Add a test helper that builds an `OfficialClientHost` on a small generated archive (as in `RuntimeTests.makeArchive`) and loads a page with `srcdoc`, sandboxed, `data:` and `blob:` frames. A `zalo-app://other` frame can no longer load (3.1), so its origin is covered by the pure-function test. The helper must run under `swift test` (already shown by a spike). Verify: a test sees each frame load
- [x] 2.2 Add one refusal logger (kind + API name, once per run) that writes to `EngineLog`, and replace the base patch's own refusal logging, which includes origins and file names. Verify: a test shows a repeat is dropped and no path or URL is written
- [x] 2.3 Test native messages from each frame. Check the origin once in each of the four handlers and remove `AppOriginReplyHandler`. Verify: app-origin frames get replies, the others get `EACCES`, and forged state never reaches `onState`
- [x] 2.4 Write a failing test that sends `no-cors` POSTs to `bridge-sync` from the sandboxed and `data:` frames, then require an exact `Origin`. Verify: the test fails on the base patch, then passes with zero handler calls, and the main frame's sync call still returns its value
- [x] 2.5 Replace the script guard with `self.origin`. Verify: foreign frames have no `__zaloBridgeSpec`, `$zelectron` or `__zaloNet`, and the same-origin frames have all three

## 3. Navigation and network

- [x] 3.1 Extract the navigation rule into a pure function and tighten it to the spec. Verify: a table test covers every scheme for main frame, subframe and new window, including `zalo-app://other`, main-frame `about:blank` is allowed, and cancellations are logged except for external links
- [x] 3.2 Restrict `znet` schemes before transport selection, with `error` then `close` for refused sockets. Verify: a `file://` request for a temp file returns an error and no body with the helper unavailable, and tests cover allowed and refused schemes in mixed case and the logged refusal
- [ ] 3.3 Confirm that no wire behavior changed. Verify: `ClientFingerprintTests` and `FingerprintProxyTests` pass unmodified, and the `NetworkProxy` diff touches no header code
- [x] 3.4 Put the inspector rule in a function of (debug build, environment) and test its four cases. Document `OLAZ_INSPECT` in README's developer section. Verify: tests pass and the README text matches the code

## 4. Files

- [x] 4.1 Move the path check to `ZaloPlatform` with writable and readable root lists, using `olaz-screenshots` instead of the whole temp directory and adding `MediaLoader.legacyLocalRoots` as read-only. Verify: tests cover each root (the legacy one readable but not writable), a sibling folder with the same prefix, `..`, a symlink leading out, and empty and relative paths
- [x] 4.2 Route every read in `FileSystemBridge` and `FileManagerBridge` through it, logging refusals. Verify: a test calls each read API with a file outside the roots and gets no content
- [x] 4.3 Validate both ends of `move` and `copy` before changing anything, and require a writable `move` source, logging refusals. Verify: tests show that a refused or missing source leaves the destination's bytes intact and the source in place
- [x] 4.4 Move `ShellOpenPolicy` to its own file, use its type check in `MessageBubble` and `CloudSupport`, and delete both `mayExecute` copies. Verify: one blocked-extension list remains (`grep`), and tests cover the code, disguised-link and execute-bit scenarios
- [x] 4.5 Confine `openPath` and `showItemInFolder` to readable folders, logging refusals. Verify: a test with an injected opener records no open or reveal for outside paths and code, and one open for a PDF

## 5. Integration

- [x] 5.1 Run the full suite three times. Verify: no failures beyond the timing-sensitive `queueIsLIFOAndDropsCancelledWork`, and any failure of it is reported
- [x] 5.2 Build the app with `scripts/make-app.sh debug`. Verify: it bundles, and the report states whether the Go helper was included
- [ ] 5.3 (manual) Log in by QR, relaunch to restore the session, send and receive text, and run phone sync. Verify: all work and `engine.log` shows no unexpected refusals
- [ ] 5.4 (manual) Send a photo, a video and a Desktop file, and a screenshot. Download a file and an album, open a PDF, view My Cloud, use a sticker, show a notification. Verify: all work and `engine.log` shows no unexpected refusals
- [ ] 5.5 (manual) Place a voice and a video call. Verify: both connect
- [ ] 5.6 (manual) Run a release build. Verify: Safari's Develop menu does not list Olaz, and does with `OLAZ_INSPECT=1`
