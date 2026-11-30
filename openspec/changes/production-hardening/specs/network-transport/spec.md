# Spec Delta

## Purpose

Makes native transfers complete or failed, never silently partial, and keeps one connection's trouble from affecting the rest.

## ADDED Requirements

### Requirement: Incomplete transfers are never kept
A transfer that was cancelled, stalled or cut short SHALL NOT be stored or reported as complete.

#### Scenario: Cancelled download
- **WHEN** a download is cancelled before its last byte
- **THEN** no file remains under its final name, and the next request downloads it again

#### Scenario: Stalled stream
- **WHEN** a stream stops before its end
- **THEN** the helper reports an error, not completion

### Requirement: Large responses do not freeze networking
Handling a response SHALL take time proportional to its size.

#### Scenario: Large response
- **WHEN** a 32 MB response arrives
- **THEN** it is delivered within seconds, and realtime frames keep flowing

### Requirement: One stalled peer does not block others
A WebSocket peer that stops reading SHALL NOT delay other requests or the user interface.

#### Scenario: Peer stops reading
- **WHEN** a socket's peer stops reading while data is being sent
- **THEN** other requests are answered and the main thread stays responsive

### Requirement: A helper that does not answer is abandoned
Starting the helper SHALL be bounded in time.

#### Scenario: Mute helper
- **WHEN** the helper starts but never answers
- **THEN** requests fall back within seconds of the stated limit

### Requirement: A helper that stops answering is replaced
A running helper that stops answering SHALL be ended and replaced within about half a minute. What it held SHALL fail once and SHALL NOT be sent again.

#### Scenario: Helper hangs
- **WHEN** the helper hangs while requests or sockets are open
- **THEN** they end with an error, and the next request is served by a new helper

### Requirement: Flowing transfers are not cut
A page request without its own timeout SHALL be limited only by the wait for its first byte and by silence, not by its total duration.

#### Scenario: Slow but steady download
- **WHEN** a response keeps arriving for longer than a minute
- **THEN** it completes

#### Scenario: Silence
- **WHEN** nothing arrives for a minute
- **THEN** the request ends with a timeout

### Requirement: A silent handshake holds up nothing for long
Connecting and the TLS handshake SHALL be bounded to about 15 seconds each, however long the request itself may take, and every request SHALL be answered by its own deadline.

#### Scenario: Server accepts and stays silent
- **WHEN** a server accepts a connection and never answers the TLS handshake
- **THEN** that request fails within the bound, and requests waiting behind it keep their deadlines

### Requirement: A working helper is never bypassed
Requests SHALL NOT move to another network stack because the helper is busy, or after a single crash.

#### Scenario: Large concurrent uploads
- **WHEN** several large uploads are made at once
- **THEN** all of them go through the helper

#### Scenario: First request after a crash
- **WHEN** the helper has crashed for the first time
- **THEN** the next request starts it again

### Requirement: The helper exits with Olaz
The helper SHALL exit, closing its connections, soon after Olaz ends for any reason.

#### Scenario: Force quit
- **WHEN** Olaz is killed
- **THEN** its helper is gone within ten seconds

### Requirement: Sockets belong to one page
A page's sockets SHALL end with it, and socket identifiers SHALL NOT collide between pages or page loads.

#### Scenario: Renderer crash
- **WHEN** a page is reloaded after a crash and opens its first socket
- **THEN** the socket connects

### Requirement: Dead connections are replaced
After the machine wakes, or the interface, gateway or address it uses changes, requests SHALL NOT reuse connections from before. Changes to other interfaces SHALL NOT disturb transfers.

#### Scenario: Wake from sleep
- **WHEN** the machine wakes and the old path is dead
- **THEN** the next request uses a new connection

#### Scenario: Another interface appears
- **WHEN** a dock, phone or VPN interface appears beside the one in use
- **THEN** transfers and sockets continue

### Requirement: A request is not sent twice
A request that may have reached the server SHALL NOT be repeated unless it is safe to repeat.

#### Scenario: Helper lost during a POST
- **WHEN** the helper dies after accepting a POST
- **THEN** the page receives an error, and the POST is not sent again

### Requirement: Cookies stay in their domain
A response SHALL only set cookies for its own host or a parent domain of it.

#### Scenario: Foreign domain
- **WHEN** a response from another site sets a cookie for a Zalo domain
- **THEN** the cookie is ignored

### Requirement: Media requests carry the captured identity
Image, file and cloud downloads made through the helper SHALL carry the captured User-Agent and Accept-Encoding, and SHALL be decoded.

#### Scenario: Image or file
- **WHEN** media is loaded through the helper
- **THEN** the request carries the values recorded in `wire-fingerprint.md`, each once

### Requirement: Outgoing requests keep their fingerprint
Reliability changes SHALL NOT alter request headers, header order or the TLS hello. Only changes that bring a request closer to the capture may.

#### Scenario: Before and after
- **WHEN** the same request or socket upgrade is made before and after the change
- **THEN** the bytes the server sees for headers and hello have the same shape
