# Tasks

Each test must be seen failing first.

## 1. Scrolling back

- [x] 1.1 Load decision and held page as pure functions. Verify: table tests, each condition broken on purpose
- [x] 1.2 Message list uses them, with the exact offset. Verify: test that hosts the real list: requests when opened, when scrolled, limit, order of holding and showing, and the row's place on screen
- [x] 1.3 `loadMore` waits for the official loader. Verify: adapter test
- [x] 1.4 Shape-only log line when a page is requested. Verify: log shows request and merge
- [ ] 1.5 (manual) Scroll back with a trackpad in a direct and a group chat, in a release build

## 2. Show in chat

- [ ] 2.1 Facts: official jump and bottom loader, their results, requests and state, for direct and group chats. Verify: recorded in design.md
- [x] 2.2 Adapter: jump, newer pages, return to newest. Verify: adapter tests with fake services (loaded, not loaded, gone, other chat, hidden)
- [x] 2.3 List loads in both directions and returns to the newest. Verify: tests on the hosted list
- [x] 2.4 "Show in chat" in the shared media list, the viewer and the pinned bar, labelled for VoiceOver. Verify: tests and build
- [ ] 2.5 (manual) Jump to an old photo in a direct and a group chat, scroll both ways, return
