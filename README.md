# Blood Letter

Blood Letter is a Markdown editor and reader for macOS and Linux built from a
shared Blood codebase: GitHub-flavored Markdown analysis, syntax highlighting,
and document rules ([reader/core](reader/core)), per-document SQLite view
settings ([reader/viewstate](reader/viewstate)), signed self-updates
([reader/updates](reader/updates)), and the cross-platform UI
([reader/app](reader/app)), with thin native OS integration shims on macOS and
Linux. The database stores file paths and view settings. Document text and
unsaved edits stay out of it.

## Linux editor and reader

### Install a release

From [GitHub Releases](https://github.com/rselbach/bloodletter/releases), download
one Linux file for your `uname -m` architecture (`x86_64` or `aarch64`) and
its matching `.sha256` file. Verify it with `sha256sum -c <filename>.sha256`
in the download directory. Replace `<filename>` with the full package name.

| Format | Install or run |
| --- | --- |
| Debian / Ubuntu `.deb` | `sudo apt install ./<filename>` |
| Fedora `.rpm` | `sudo dnf install ./<filename>` |
| Arch `.pkg.tar.zst` | `sudo pacman -U ./<filename>` |
| AppImage | `chmod +x ./<filename> && ./<filename>` |
| Flatpak | `flatpak install --user ./<filename>` |
| Snap | `sudo snap install --dangerous --classic ./<filename>` |

These are direct downloads. Flatpak uses the Freedesktop 25.08 runtime from
Flathub. The Snap has no store signature and uses classic confinement, which
gives it the same host access as a native application. Both the Snap and
AppImage use the host libraries listed below.

For a per-user installation with built-in updates, choose the `.tar.gz`.
Set the release version without the leading `v` and run the following commands.

```sh
version=0.1.0
arch=$(uname -m)
archive="Bloodletter-${version}-linux-${arch}.tar.gz"
sha256sum -c "${archive}.sha256" &&
  tar -xzf "${archive}" &&
  "./bloodletter-linux-${arch}/install"
```

The archives are built on Ubuntu 24.04 and bundle wgpu-native. You need
the Wayland and X11 libraries, GLib/GIO, SQLite 3, HarfBuzz, FreeType,
Fontconfig, fonts, a Vulkan driver and a desktop portal for file dialogs.
Updates use `curl` and GNU tar.
The installer puts the app under `~/.local` and adds a desktop entry and a
`bl` shortcut when available. Add `~/.local/bin` to your `PATH` to use it.
Run `./install uninstall` from the extracted directory to remove the app.

### Updates

Choose **File → Check for Updates…** to see your version and check for a
newer stable release. You can also run `bl --version`. Stable builds check
automatically ten seconds after launch and hourly while open.

For a writable, user-owned installation under `~/.local`, Blood Letter verifies
the signed feed, downloads the archive for your architecture, and checks its
size and SHA-256. The status bar shows the download percentage.
Click **Update ready** in the status bar to read the release
notes or restart. **Keep Working** leaves the update ready for the next
normal quit. Cancelling a save prompt cancels the restart.

Once all windows approve closing, Blood Letter tests the new executable’s
version and swaps the executable and renderer together. Restart reopens
your saved files. Packages, custom prefixes and read-only installations offer
the release page instead. Source builds and prereleases only check manually
and never replace themselves.

### Build from source

Use Blood 0.0.30, Clang 19 or newer, LLD, and a Vulkan driver. On Ubuntu,
install the development packages for Blood's Wayland and X11 backends.

```sh
sudo apt install make curl clang lld libwayland-dev wayland-protocols libxkbcommon-dev libxcb1-dev \
  libxcb-randr0-dev libfreetype-dev libharfbuzz-dev libfontconfig-dev libsqlite3-dev \
  fonts-liberation mesa-vulkan-drivers xdg-utils libglib2.0-dev xdg-desktop-portal
```

On Ubuntu 24.04, use `clang-19 lld-19` in the command above and run
`export PATH="/usr/lib/llvm-19/bin:$PATH"` before building.

Download the [wgpu-native v29.0.1.1 Linux release](https://github.com/gfx-rs/wgpu-native/releases/tag/v29.0.1.1)
for your architecture. From the extracted directory, install its headers and shared library.

```sh
sudo install -d /usr/local/include/webgpu
sudo install -m 644 include/webgpu/*.h /usr/local/include/webgpu/
sudo install -m 755 lib/libwgpu_native.so /usr/local/lib/
```

From the repository root, build and start a blank document or open one or more UTF-8 files.

```sh
make
./bloodletter
./bloodletter "examples/After hours.md" README.md
```

The first build downloads and verifies the pinned Blood sources for the
[reader workspace](reader/workspace.blood) in `reader/pkg`. With
`wayland-protocols` installed, the build generates Blood’s optional
text-input-v3 bindings into `reader/pkg/ui/linux/third_party` for Wayland
input methods.

### Install and distribute

With `patchelf` installed, run `make install` to install under `~/.local`.
Run `make uninstall` to remove the app. Both the source and archive installers
support `PREFIX` and `DESTDIR` and leave your documents and view settings in place.

```sh
bl
bl README.md "examples/After hours.md"
```

On a session bus, the launcher sends files to the running app. Opening a file
again selects its existing tab across windows. On X11 the app asks the window
manager to activate that window. On Wayland you may need to focus it yourself.
Without a session bus each launch runs independently.

`make dist` creates `bloodletter-linux-<architecture>.tar.gz` with the same
contents as a release archive.

### Use

- Use Ctrl+T or Ctrl+N for a new tab. Ctrl+O opens one or more files in tabs.
  Ctrl+Shift+N opens a new window.
- Drag a tab outside the window or use **File → Detach Tab** (Ctrl+Shift+D).
  **File → Merge Windows** (Ctrl+Shift+M) collects all tabs in the current window.
- The tab strip appears when you have two or more documents. Click a tab or
  use Ctrl+Tab and Ctrl+Shift+Tab to move between them. Each tab keeps its own
  edits, undo history, view mode, outline and scroll positions.
- A dot marks unsaved changes. Ctrl+S saves the current tab and Ctrl+Shift+S
  saves it under a new name. Ctrl+W closes the tab and Ctrl+Shift+W closes
  the window. With multiple windows, Ctrl+Q and the window close button offer
  **Close Window** or **Quit All**. Cancelling a quit keeps all edits open.
- New documents start in **Edit**. Files open in **Read** (Ctrl+3) on first use.
  Use **Edit** (Ctrl+1) for the dark Markdown editor or **Split** (Ctrl+2)
  to see the live preview on the same light background as **Read**.
- Split places the editor on the left and the preview on the right. In narrow
  windows the preview moves below the editor. Scroll either pane independently
  and click a pane to give it keyboard focus.
- Toggle **Outline** with Ctrl+Shift+O or hide it with Escape. The heading list
  updates as you type and highlights the current section as you scroll. Click a
  heading to jump to it. In Split, both panes move to the heading.
- Edit and Split number each source line once. The current line stays highlighted
  across all its wrapped rows.
- The status bar shows the word count and estimated reading time at 220 words
  per minute. In Edit and Split it also shows the line and column at the start
  of the selection when the window is wide enough.
- Edit and Split highlight Markdown as you type. Headings, list markers, tasks,
  quotes, links, images, emphasis and code stay visible in the source.
  Fenced code uses a single color regardless of language.
- In either pane, drag to select, double-click a word or triple-click a line.
  Shift+click extends the selection. Ctrl+A selects all and Ctrl+C copies
  from the focused pane. The preview copies rendered text, including link
  labels and tab-separated table cells.
- In the editor, use Shift+arrow keys to extend a selection and Ctrl+← or Ctrl+→
  to move by word. Ctrl+X cuts and Ctrl+V pastes. Ctrl+Z undoes an edit and
  Ctrl+Shift+Z redoes it. Long lines wrap without adding line breaks to the file.
- The first save prompts for a filename. Saves are atomic.
  If the file changed or disappeared on disk,
  Blood Letter asks before replacing it. Closing with unsaved changes offers
  Save, Discard or Cancel.
- In the preview, scroll with the mouse, arrow keys, Page Up, Page Down, Space or Shift+Space.
  Home and End jump to the top and bottom. Ctrl+↑ and Ctrl+↓ move between headings.
  Drag the horizontal scrollbar or use Shift+scroll over wide tables and code blocks.
- Use **Aa** to change text size and click the percentage to reset it.
  In narrow windows use **File → Text Size**. Ctrl+=, Ctrl+− and Ctrl+0
  also enlarge, shrink and reset text.
- **File → About Blood Letter** shows the version and links to GitHub and release notes.
- Click HTTP, HTTPS or mail links to open them with `xdg-open`. Raw HTML stays
  inert. Images load only from the document folder and its subdirectories.
  Remote URLs, parent paths and symlinks fall back to the image description.

Open and Save As use the XDG Desktop Portal over D-Bus via GIO. Your desktop
needs a running session bus and a portal backend that supports FileChooser.
Blood Letter has no GTK dependency. If the portal is unavailable, you can
still open a file from the command line and save edits to it with Ctrl+S.

Reopening a file restores the mode, selection, scroll positions, outline
visibility and zoom. The database lives at `$XDG_STATE_HOME/bloodletter/state.sqlite3`
(normally `~/.local/state/bloodletter/state.sqlite3`). When you reopen a document
for the first time after upgrading, Blood Letter imports its old JSON settings
and leaves the original file in place.

Run `make test` to run all Blood workspace, updater, and app tests.

## macOS editor and reader

### Build and run

Use Blood 0.0.30 and Xcode 26 or later on Apple silicon. The build uses Xcode’s
asset compiler for the light and dark app icons. The app runs on macOS 15 or
later. From this directory, build the locally signed app and open the sample.

```sh
make
open -a "${PWD}/Blood Letter.app" "${PWD}/examples/After hours.md"
```

The first build downloads and verifies the pinned Blood UI sources for the
[reader workspace](reader/workspace.blood) in `reader/pkg`. For development,
run `make reader-deps && (cd reader && blood run reader.main -- "../examples/After hours.md")`
or omit the file to start with a blank document. Run `make test` for the
document, parser, SQLite viewstate, updater, and app tests.

### Use

On launch, the app installs `~/.local/bin/bl` if that path is free. With
`~/.local/bin` on your `PATH`, run `bl` to launch or focus Blood Letter, or
pass one or more existing files, for example `bl README.md "examples/After hours.md"`.

- Press ⌘1, ⌘2, or ⌘3 for Edit, Split, or Read. Use the outline to jump to a heading.
- Press ⌘N or ⌘T for a new tab and ⇧⌘N for a separate window. Drag a tab out
  to make a window, or choose File → Merge Windows to bring them together.
- Press ⌘O to open one or more files. Opening a file that's already open selects its tab.
- Press ⌘S to save, ⇧⌘S to save under a new name, or ⌘W to close the current tab.
- Use Aa to change text size. Press ⌘0 to reset it.

Files open in Read by default. When you reopen a file, Blood Letter restores its
last mode, zoom, cursor or selection, and scroll positions in both panes.
It stores this information automatically by file path in
`~/Library/Application Support/Bloodletter/state.sqlite3`.

Documents are UTF-8. The reader escapes raw HTML and displays local images from
the document folder and its subfolders. Remote images are blocked. Edit Markdown
in the source pane to change task checkboxes.

### Updates

Stable releases check for updates ten seconds after launch and hourly while
open. You can also choose **File → Check for Updates…**. Click **Update
ready** in the status bar to see release notes or restart. If you keep working,
Blood Letter installs the verified update on the next normal quit. Canceling a
save prompt cancels the restart or quit and leaves the update ready.

The shared Blood updater checks the signed feed, ZIP size and SHA-256, then
verifies the app's identity, version, architecture, Developer ID and
notarization before replacing the bundle. A read-only copy offers the DMG
instead. Local builds and prereleases only check manually and never replace
themselves.

## Release

Push a tag such as `v0.1.0` to publish an Apple silicon DMG and update ZIP,
all seven Linux formats above for x86-64 and ARM64, and a SHA-256 checksum
for each download.
A tag such as `v0.2.0-rc.1` creates a prerelease.

The [release workflow](.github/workflows/release.yml) tests and builds each
target on a native runner. It installs each Linux archive into a temporary
directory and checks the desktop entry, bundled renderer, and launcher. It
builds each package from that archive and verifies the packaged executable's
version. Only the Linux tarballs go into the signed feed alongside the macOS
downloads. Both platforms use the Actions run number to order updates.
All three builds must pass before publication.

On macOS the app uses the numeric part of the tag as its version.
The workflow signs and notarizes the app and disk image, staples both and
verifies the packaged copies.
Stable tags also publish [update.json](https://rselbach.github.io/bloodletter/update.json)
through GitHub Pages after checking the published downloads for both platforms.
Keep the Apple credentials and `SPARKLE_EDDSA_PRIVATE_KEY` in the tag-restricted
`release` environment. The Blood feed signing tool (`updates.sign_feed.main`) checks that
the Ed25519 key matches the single pinned public key in
`reader/updates/feed.blood`. Preserve increasing workflow run numbers across
releases.
