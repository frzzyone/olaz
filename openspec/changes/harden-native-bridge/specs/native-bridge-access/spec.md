# Spec Delta

## Purpose

Defines which documents inside the hosted renderer may reach native code, and limits the navigations, URL schemes and inspection that could widen that access.

## ADDED Requirements

### Requirement: Native messages are accepted only from the app origin
The system SHALL process a native message only when the sending frame's security origin is exactly `zalo-app://local`. It SHALL reject every other message with no side effect.

#### Scenario: Main frame
- **WHEN** the renderer's main frame sends a bridge, network, state or log message
- **THEN** the message is processed

#### Scenario: Same-origin subframe
- **WHEN** an unsandboxed `srcdoc`, `about:blank` or `blob:` frame created by the renderer sends a message
- **THEN** the message is processed

#### Scenario: Opaque-origin frame
- **WHEN** a sandboxed frame or a `data:` frame sends a bridge or network message
- **THEN** the reply is an `EACCES` error and no handler runs

#### Scenario: Different host on the app scheme
- **WHEN** a frame at `zalo-app://other` sends a message
- **THEN** it is rejected

#### Scenario: Forged renderer state
- **WHEN** a foreign frame posts a state snapshot or a log line
- **THEN** it is dropped and the native interface does not change

### Requirement: The synchronous bridge requires the app origin
The synchronous bridge endpoint SHALL run a call only when the request carries an `Origin` header equal to `zalo-app://local`. A missing header SHALL be treated as foreign.

#### Scenario: Renderer call
- **WHEN** the renderer makes a synchronous bridge call
- **THEN** it runs and returns its value

#### Scenario: Foreign origin
- **WHEN** a request carries any other origin, including `null`
- **THEN** the response is 403 and no handler runs

#### Scenario: Missing origin
- **WHEN** a sandboxed or `data:` frame sends a `no-cors` POST, which carries no `Origin`
- **THEN** the response is 403 and no handler runs

### Requirement: Host scripts run only in app documents
Injected host scripts SHALL have no effect in a document whose origin is not `zalo-app://local`.

#### Scenario: Foreign frame
- **WHEN** a sandboxed, `data:`, `https:` or other-host frame loads
- **THEN** it has no `$z*` globals and no bridge specification, and its `fetch`, `XMLHttpRequest` and `WebSocket` are WebKit's own

#### Scenario: Same-origin subframe
- **WHEN** a same-origin subframe loads
- **THEN** host scripts run in it as they did before

### Requirement: Navigation is limited by frame and scheme
The main frame SHALL load only `zalo-app://local` pages and `about:blank`. Subframes SHALL load only `zalo-app://local`, `https`, `about`, `blob` and `data` URLs. Any other navigation SHALL be cancelled.

#### Scenario: External link in the main frame
- **WHEN** the main frame, or a link requesting a new window, navigates to an `http` or `https` URL
- **THEN** the navigation is cancelled and the URL opens in the default browser

#### Scenario: Main frame to a generated document
- **WHEN** the main frame navigates to a `data:` or `blob:` URL
- **THEN** the navigation is cancelled

#### Scenario: App page chosen by a foreign frame
- **WHEN** a frame outside the app origin navigates any frame to an app page
- **THEN** the navigation is cancelled

#### Scenario: File picker opened by a foreign frame
- **WHEN** a frame outside the app origin opens a file picker while the user's pick is pending
- **THEN** it receives no files and the pick stays available to the app

#### Scenario: Subframe to another scheme
- **WHEN** a subframe navigates to `http`, `file` or a custom scheme
- **THEN** the navigation is cancelled and nothing is opened externally

#### Scenario: Host shutdown
- **WHEN** Olaz shuts the host down
- **THEN** the blank page still loads and the renderer stops

### Requirement: The network bridge carries only web traffic
The network bridge SHALL perform HTTP operations only for `http` and `https` URLs and open sockets only for `ws` and `wss` URLs, whichever transport is in use.

#### Scenario: File URL
- **WHEN** an HTTP operation names a `file:` URL and the fingerprint helper is unavailable
- **THEN** it returns an error and no file content

#### Scenario: Unsupported socket URL
- **WHEN** a socket is opened with any other scheme
- **THEN** the page receives an error followed by a close, and no connection is made

#### Scenario: Normal traffic
- **WHEN** the renderer makes an `http`, `https`, `ws` or `wss` request
- **THEN** its URL, headers and order are the same as before this change

### Requirement: Refusals are recorded without private data
Every refused message, synchronous call, navigation, URL scheme, file access and open SHALL be recorded in the engine log by kind and API name. The record SHALL NOT contain a path, URL, argument or payload.

#### Scenario: Refused file read
- **WHEN** a renderer file read is refused
- **THEN** the engine log names the API and does not contain the path

#### Scenario: Failed handler
- **WHEN** a bridge handler fails with a file or system error
- **THEN** the engine log records the error's code, not its description

#### Scenario: Repeated refusals
- **WHEN** the same refusal happens many times
- **THEN** it is recorded once per run

### Requirement: Release builds are not inspectable by default
Release builds SHALL disable Web Inspector unless `OLAZ_INSPECT=1` is set in the environment.

#### Scenario: Release build
- **WHEN** a release build starts without `OLAZ_INSPECT`
- **THEN** the web view is not inspectable

#### Scenario: Explicit opt-in
- **WHEN** a release build starts with `OLAZ_INSPECT=1`, or a debug build starts
- **THEN** the web view is inspectable
