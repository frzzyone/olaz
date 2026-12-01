# Spec Delta

## Purpose

Bounds what message content written by other people can make the app do: no crashes, no launches, and no bypassed protections.

## ADDED Requirements

### Requirement: Content cannot grow without bound
Expanding a message's placeholders SHALL be done in one pass with a limit on the result.

#### Scenario: Nested placeholders
- **WHEN** a highlight's name contains another placeholder
- **THEN** it is shown as text and not expanded again

### Requirement: Only safe links are clickable
Text in a message SHALL become a link only for `http`, `https`, `mailto` and `tel`, and no other scheme SHALL be opened from message text.

#### Scenario: Dangerous scheme
- **WHEN** a message contains `smb:`, `file:`, `shortcuts:` or another scheme
- **THEN** it is plain text, and clicking it opens nothing

### Requirement: Hostile values do not crash the app
Counts, sizes and dates from content SHALL be clamped to what the app can represent.

#### Scenario: Huge reaction totals
- **WHEN** reaction counts exceed the integer range
- **THEN** the popup opens with a clamped total

### Requirement: Editing next to a mention is safe
Deleting or replacing text at a mention SHALL remove the whole mention without recursion.

#### Scenario: Delete at a mention
- **WHEN** the user presses delete next to an `@mention`
- **THEN** the mention is removed and the app keeps running

### Requirement: Protections fail closed
When the official check for protected content is missing or does not answer, copying and forwarding messages and sending attachments to a group SHALL be refused. Text messages and reminders SHALL NOT depend on that check.

#### Scenario: Check missing
- **WHEN** the privacy check cannot be found or times out
- **THEN** the action is refused

#### Scenario: Text while the check is missing
- **WHEN** the check cannot be found and the user sends text
- **THEN** it is handed to the official client, which applies its own rules

### Requirement: A screenshot sends only itself
Sending a screenshot SHALL send only an image placed on the pasteboard after that capture began.

#### Scenario: Capture wrote nothing
- **WHEN** the capture tool ends without writing an image
- **THEN** nothing is sent, whatever the pasteboard held before
