# chat-history

## ADDED Requirements

### Requirement: Older messages load ahead
While the reader scrolls back, Olaz SHALL request the next older page before the top is reached, one request at a time.

#### Scenario: Scrolling back
- **WHEN** the reader is away from the newest messages and within three screens of the oldest loaded one
- **THEN** the next page is requested without a further wait

#### Scenario: Opening a chat
- **WHEN** a chat is opened and not scrolled
- **THEN** no page is requested beyond what fills the view

#### Scenario: Nothing scrolls
- **WHEN** pages keep landing and the reader does not scroll
- **THEN** no more than five are requested

#### Scenario: The official loader is busy
- **WHEN** a page is requested while the official client is still loading one
- **THEN** the request waits for it and is not lost

### Requirement: A page that lands does not move the view
The message at a given place on screen SHALL stay there when older messages are inserted.

#### Scenario: Landing while scrolling
- **WHEN** a page arrives while the view is moving and the reader is not at the top
- **THEN** it is inserted when the movement ends

#### Scenario: Reaching the top
- **WHEN** the reader is at the top and a page is waiting or arrives
- **THEN** it is inserted at once

#### Scenario: A message arrives meanwhile
- **WHEN** a new message arrives while an older page is waiting
- **THEN** the new message is shown at once

### Requirement: Show in chat
From the shared media list, the viewer and a pinned message, Olaz SHALL be able to show the message in its chat, loaded or not, with the official client's jump.

#### Scenario: A message that is not loaded
- **WHEN** the user chooses "Show in chat" for an old photo
- **THEN** the chat shows that message and the ones around it

#### Scenario: The message is gone
- **WHEN** the message was deleted or cannot be loaded
- **THEN** the user is told, and the chat stays where it was

#### Scenario: A locked or hidden chat
- **WHEN** the chat is hidden and locked
- **THEN** nothing of it is shown until it is unlocked

### Requirement: Both directions after a jump
After a jump Olaz SHALL load newer messages as the reader scrolls down, and offer one action to return to the newest.

#### Scenario: Scrolling down
- **WHEN** the reader scrolls down from a message reached by a jump
- **THEN** newer messages load until the newest, with no gap shown as if it were continuous

#### Scenario: Returning
- **WHEN** the reader chooses the newest messages, or sends a message
- **THEN** the chat shows the newest messages
