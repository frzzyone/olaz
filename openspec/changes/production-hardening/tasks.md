# Tasks

Tests run with Xcode 27 and never contact live services. Each task's test must be seen failing before the fix.

## 1. Runtime and release

- [x] 1.1 Gate live-network tests behind `OLAZ_NETWORK_TESTS`. Verify: they are skipped without it
- [x] 1.2 Bound the archive parser. Verify: malformed-archive tests pass without a trap
- [x] 1.3 Fall back only on 404/410, and drain tool output. Verify: tests with a local server and a noisy tool
- [x] 1.4 Verify ZaloCap before each start. Verify: an unsigned tool is refused
- [x] 1.5 Single-instance lock before any data is opened. Verify: a second holder is refused and a dead one is not
- [x] 1.6 Make release builds complete: fresh helper, both architectures, version, clean tree, licences. Verify: script runs with Go hidden and with a stale helper both fail
- [x] 1.7 Add CI with least privilege and pinned actions. Verify: its commands pass locally

## 2. Data and accounts

- [x] 2.1 Concurrent opens. Verify: hundreds of racing opens succeed
- [x] 2.2 One migrator, and release on page end. Verify: race, abandonment and slow-migration tests
- [x] 2.3 Closed-connection safety. Verify: statements racing close complete or fail cleanly
- [x] 2.4 Embedded NUL. Verify: round-trip test
- [x] 2.5 Corrupt store and lost backend choice. Verify: file unchanged, backend kept
- [x] 2.6 Logout resets every per-account field and removes banners. Verify: a test lists the engine's account state after logout
- [x] 2.7 Log privacy, cap, background writes, no crash. Verify: private strings never reach the file, rotation works, a closed handle is ignored

## 3. Network and helper

- [x] 3.1 Cancelled and stalled transfers. Verify: Go and Swift tests
- [x] 3.2 Linear frame parser. Verify: a 32 MB response completes within seconds
- [x] 3.3 Per-socket writer and no main-thread blocking. Verify: Go test with a non-reading peer, Swift test with a stopped helper
- [x] 3.4 Bounded helper start, and exit with parent. Verify: mute helper and killed parent
- [x] 3.5 Socket ids and cleanup on reload. Verify: test
- [x] 3.6 Restart on wake and path change. Verify: test of the trigger and debounce
- [x] 3.7 No POST replay, cookie domain check, timeout mapping, port bounds. Verify: tests
- [x] 3.8 Update the vulnerable Go module. Verify: `go mod verify`, tests, and the captured JA3, JA4 and HTTP/2 values unchanged

- [x] 3.9 No total limit on page requests that name none. Verify: Go and Swift tests, and a 75 s response completes
- [x] 3.10 Replace a helper that stops answering. Verify: stopped-process test
- [x] 3.12 Captured User-Agent and Accept-Encoding on media requests. Verify: header test, and decoding through the real helper
- [x] 3.11 Settle the tasks of an ended page. Verify: `SharedWorkerRouterTests`

- [x] 3.13 Findings of the network review: bounded handshakes, deadlines behind the library's locks, no bypass by large uploads or a crash, slow stream starts, route identity, CI and release `lipo` calls. Verify: Go and Swift tests, and the capture unchanged

## 4. Content and sending

- [x] 4.1 One-pass bounded placeholders. Verify: nested payload stays small
- [x] 4.2 Safe link schemes. Verify: scheme table
- [x] 4.3 Mention deletion and clamped totals. Verify: crash tests
- [x] 4.4 Fail-closed protections, and delete confirmation. Verify: missing-module tests
- [x] 4.5 Hidden chats per account. Verify: foreign-key test
- [x] 4.6 Send isolation and late settlement. Verify: fake-clock tests
- [x] 4.7 Drafts per conversation. Verify: test
- [x] 4.8 Screenshot change count. Verify: test
- [x] 4.9 Keyboard and label basics for the controls the audit named. Verify: labels present

## 5. Integration

- [x] 5.0 Close the gaps between the fix sets: a banner reply answered after logout, a renderer crash whose reload never starts, private text in socket diagnostics. Verify: `FixSetSeamTests`, each seen failing first
- [x] 5.1 Review every change independently of its author. Verify: findings resolved or listed
- [ ] 5.2 Full suite ten times, Go race tests, debug and release builds. Verify: no failures
- [ ] 5.3 (manual) Two accounts: log out, log in, check for leftovers
- [ ] 5.4 (manual) Sleep and wake, Wi-Fi switch, large download, large sync
- [ ] 5.5 (manual) Screenshot, mentions, album, drafts, hidden chats, calls
