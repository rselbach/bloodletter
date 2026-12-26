# Blood Letter

A Markdown editor and reader for macOS with native tabs and windows. Blood owns the documents,
commands, atomic saves, syntax marks, outline, and GitHub-flavored Markdown
rendering. An Objective-C adapter hosts AppKit's text view and WebKit's reader.

## Build and run

Use Blood 0.0.22 and Xcode 26 or later on Apple silicon. The build uses Xcode’s
asset compiler for the light and dark app icons. The app runs on macOS 15 or
later. From this directory, build the locally signed app and open the sample.

```sh
blood pkg fetch
make
open -a "${PWD}/Blood Letter.app" "${PWD}/examples/After hours.md"
```

For development, run `blood run -- "examples/After hours.md"` or omit the file
to start with a blank document. Run `make test` for the document, parser,
SQLite state and update tests.

## Use

On launch, the app installs `~/.local/bin/bl` if that path is free. With
`~/.local/bin` on your `PATH`, run `bl` to launch or focus Blood Letter, or
pass one or more existing files, for example `bl README.md "examples/After hours.md"`.

- Press ⌘1, ⌘2, or ⌘3 for Edit, Split, or Read. Use the outline to jump to a heading.
- Press ⌘N or ⌘T for a new tab and ⇧⌘N for a separate window. Drag a tab out
  to make a window, or choose Window → Merge All Windows to bring them together.
- Press ⌘O to open one or more files. Opening a file that's already open selects its tab.
- Press ⌘S to save, ⇧⌘S to save under a new name, or ⌘W to close the current tab.
- Use Aa to change text size. Press ⌘0 to reset it.

Files open in Read by default. When you reopen a file, Blood Letter restores its
last mode, cursor or selection, and scroll positions in both panes.
It stores this information automatically by file path in
`~/Library/Application Support/Bloodletter/state.sqlite3`.

Documents are UTF-8. The reader escapes raw HTML and displays local images from
the document folder and its subfolders. Remote images are blocked. Edit Markdown
in the source pane to change task checkboxes.

## Updates

Stable releases check for updates ten seconds after launch and hourly while
open. You can also choose **Blood Letter → Check for Updates…**. Click **Update
ready** in the status bar to see release notes or restart. If you keep working,
Blood Letter installs the verified update on the next normal quit. Canceling a
save prompt cancels the restart or quit and leaves the update ready.

The updater checks the signed feed, ZIP size and SHA-256, then verifies the
app's identity, version, architecture, Developer ID and notarization before
replacing the bundle. A read-only copy offers the DMG instead. Local builds
and prereleases only check manually and never replace themselves.

## Release

Push a tag such as `v0.1.0` to publish an Apple silicon DMG, update ZIP and
SHA-256 checksums on GitHub Releases. A tag such as `v0.2.0-rc.1` creates a prerelease.
The app uses the numeric part of the tag as its version and the Actions run
number as its build number.

The [release workflow](.github/workflows/release.yml) tests and builds the app,
signs and notarizes the app and disk image, staples both and verifies the
packaged copies. Stable tags also publish [update.json](https://rselbach.github.io/bloodletter/update.json)
through GitHub Pages after checking the published downloads. Keep the Apple
credentials and `SPARKLE_EDDSA_PRIVATE_KEY` in the tag-restricted `release`
environment. The signing tool checks that the Ed25519 key matches the public
key in `updates/Feed.swift`. Preserve increasing workflow run numbers across releases.
