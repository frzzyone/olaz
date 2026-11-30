# Tasks

Each test must be seen failing before its fix.

## 1. Adapter

- [x] 1.1 Test harness with fake services and clock. Verify: the normal run passes on the unchanged adapter
- [x] 1.2 Hidden state, show and cancel. Verify: tests
- [x] 1.3 Waiting for the network, and no second sync. Verify: tests
- [x] 1.4 Visible outcome for every start. Verify: tests for throw, rejection, instant failure, silence, cancel and late rejection
- [x] 1.5 Install backoff and cached lookup. Verify: late services, and scans per idle hour

## 2. App

- [x] 2.1 State, texts, overlay, sidebar controls and commands. Verify: engine tests
- [x] 2.2 Keep awake, and ask on quit. Verify: policy tests

## 3. Store

- [x] 3.1 Reopen after a delete by another page. Verify: test on a real page

- [x] 3.2 A restarted worker gets its own database channel (found in the first live sync). Verify: tests on a real page, each seen failing first

## 4. Integration

- [x] 4.1 Full suite, and an independent review. Verify: findings resolved or listed
- [ ] 4.2 (manual) Live sync: accept, reject, hide, show, cancel, Wi-Fi off and on, quit. Look for `bridge:missing` lines naming `Sync2` or `diskSpace`
