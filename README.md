# Bloodletter

A single-document Markdown editor and reader for macOS. Blood owns the document,
commands, atomic saves, syntax marks, outline, and GitHub-flavored Markdown
rendering. An Objective-C adapter hosts AppKit's text view and WebKit's reader.

## Build and run

Use Blood 0.0.22 and Xcode 26 or later on Apple silicon. The build uses Xcode’s
asset compiler for the light and dark app icons. The app runs on macOS 15 or
later. From this directory, build the locally signed app and open the sample.

```sh
make
open -a "${PWD}/Bloodletter.app" "${PWD}/examples/After hours.md"
```

For development, run `blood run -- "examples/After hours.md"` or omit the file
to start with a blank document. Run `make test` for the document, parser, and
SQLite state tests.

## Use

- Press ⌘1, ⌘2, or ⌘3 for Edit, Split, or Read. Use the outline to jump to a heading.
- Press ⌘N to start a document, ⌘O to open one, ⌘S to save, or ⇧⌘S to save a copy under a new name.
- Use Aa to change text size. Press ⌘0 to reset it.

Files open in Read by default. When you reopen a file, Bloodletter restores its
last mode, cursor or selection, and scroll positions in both panes.
It stores this information automatically by file path in
`~/Library/Application Support/Bloodletter/state.sqlite3`. Use ⌘S to save
changes to the Markdown itself.

Documents are UTF-8. The reader escapes raw HTML and displays local images from
the document folder and its subfolders. Remote images are blocked. Edit Markdown
in the source pane to change task checkboxes.
