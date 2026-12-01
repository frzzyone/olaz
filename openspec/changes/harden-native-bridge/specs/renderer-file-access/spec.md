# Spec Delta

## Purpose

Confines the paths the hosted renderer can read, move, link, reveal or open to the folders Olaz itself uses, and prevents it from launching code.

## ADDED Requirements

### Requirement: Reads are confined to Olaz's folders
Renderer file reads SHALL be confined to Olaz's data folder, temp folder, screenshot folder and cache folder, the Downloads folder, the installed Zalo runtime, and the data folder of the earlier SwiftZalo app. Symbolic links SHALL be resolved before the check.

#### Scenario: Allowed path
- **WHEN** the renderer reads an existing file in one of those folders
- **THEN** it receives the content

#### Scenario: Media from a migrated account
- **WHEN** a migrated conversation refers to media in the SwiftZalo data folder
- **THEN** the renderer can read it but cannot change, move or delete it

#### Scenario: Content outside the folders
- **WHEN** the renderer reads file content elsewhere through any file API, including the attachment and viewer-key helpers
- **THEN** the call fails and returns no content

#### Scenario: Existence outside the folders
- **WHEN** the renderer checks, stats or lists a path elsewhere
- **THEN** the path is reported as absent, whether or not it exists

#### Scenario: Disk usage outside the folders
- **WHEN** the renderer asks for the disk usage of a path elsewhere
- **THEN** it receives the startup volume's figures, whether or not the path exists

#### Scenario: Link leading out
- **WHEN** a path inside an allowed folder is a symbolic link to a target outside every allowed folder
- **THEN** access is refused

#### Scenario: Relative or empty path
- **WHEN** the path is empty, not absolute, or has a `..` component
- **THEN** access is refused

### Requirement: Moving a file needs write access at both ends
A move or hard link SHALL require both source and destination to be writable by the renderer. A copy SHALL require a readable source and a writable destination.

#### Scenario: Move from outside
- **WHEN** the renderer moves a file from outside the writable folders into Downloads
- **THEN** the call fails with `EACCES` and the source stays where it was

#### Scenario: Move out of a read-only folder
- **WHEN** the renderer moves a file out of the installed runtime
- **THEN** the call fails with `EACCES`

#### Scenario: Link out of a read-only folder
- **WHEN** the renderer hard-links a file from a folder it may only read
- **THEN** the call fails with `EACCES`, because writing to the link would change the original

### Requirement: A refused operation leaves the destination intact
The system SHALL validate both ends of a move or copy before it changes anything.

#### Scenario: Invalid source with an existing destination
- **WHEN** a move or copy names a refused or missing source and a destination that exists
- **THEN** the call fails and the destination is unchanged

### Requirement: Replacing a file never destroys its source
A move or copy SHALL NOT delete its source by replacing a destination that is, or contains, that source.

#### Scenario: Onto itself
- **WHEN** a file is moved or copied onto itself
- **THEN** the call succeeds and the file is unchanged

#### Scenario: Onto its own folder
- **WHEN** an item is moved or copied onto a folder that contains it, or onto something inside itself
- **THEN** the call fails with `EINVAL` and nothing is changed

### Requirement: Opening a path never runs code
`openPath` SHALL open only documents and plain folders inside the readable folders. It SHALL NOT open an application, package, script, installer, internet-location file or executable file.

#### Scenario: Document
- **WHEN** the renderer opens a PDF in Downloads
- **THEN** it opens in its default application

#### Scenario: Code
- **WHEN** the renderer opens a `.command`, `.terminal`, `.app` or `.pkg` file, or a file with no extension and an execute bit
- **THEN** nothing is launched, the item is revealed in Finder, and the call returns false

#### Scenario: Disguised code
- **WHEN** the path is a link with a harmless name that resolves to code
- **THEN** nothing is launched

#### Scenario: Finder alias
- **WHEN** the renderer opens a Finder alias, whatever its name
- **THEN** its target is not opened

#### Scenario: Outside the folders
- **WHEN** the renderer opens or reveals a path outside the readable folders
- **THEN** nothing is opened or revealed and the call returns false

### Requirement: Renderer SQL stays in its own database
Renderer SQL SHALL NOT attach another database file or write a database to a path it names.

#### Scenario: Attach or export
- **WHEN** renderer SQL runs `ATTACH` with a file name or expression, or `VACUUM INTO`
- **THEN** the statement fails and no other file is read or created

#### Scenario: Ordinary maintenance
- **WHEN** renderer SQL runs `VACUUM`
- **THEN** it succeeds

### Requirement: One rule decides whether a file may run code
The chat file card, the cloud preview and the renderer's `openPath` SHALL block the same file types.

#### Scenario: Same file, three entry points
- **WHEN** a file of a blocked type is opened from any of the three
- **THEN** it is revealed in Finder instead of launched

### Requirement: Files the user picked stay usable
Files the user attaches SHALL reach the renderer even when they lie outside the readable folders.

#### Scenario: Attachment from the Desktop
- **WHEN** the user attaches a file from the Desktop
- **THEN** it is sent
