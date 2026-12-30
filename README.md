# ClipBar

ClipBar is a macOS menu-bar clipboard history app. It keeps the UI in an `NSStatusItem` + native `NSPopover`; it does not create a Dock icon or a normal desktop window.

## Features

- Captures text, URL pasteboard entries, and PNG/TIFF images.
- Searchable, persistent local history (up to 100 items); select an item to put it back on the clipboard.
- Filter history by all items, text, images, or URLs.
- Pause/resume monitoring, clear stored content, and register/unregister launch at login.
- Blood implements clipboard classification, payload fingerprints, duplicate lookup, and UTF-8-safe previews. AppKit/Swift is the macOS adapter for pasteboard, status-item/popover, image files, and `SMAppService`.

## Why the menu-bar UI uses AppKit

Blood's official [`pkg/ui`](https://github.com/anomalyco/blood/tree/dev/pkg/ui) draws native windows. The official repository's [system-tray/menu-bar API issue](https://github.com/anomalyco/blood/issues/169) is open, so `pkg/ui` cannot create a tray-only app today. ClipBar uses Apple's native AppKit status item and popover rather than opening a Blood desktop window, which would violate the tray-only requirement.

## Build and run

Requirements: macOS 15 or newer, Apple Silicon, Xcode Command Line Tools, and Blood 0.0.27 or newer.

```sh
export PATH="$HOME/.blood/bin:$PATH"  # if Blood was installed to its default location
./build.sh
open build/ClipBar.app
```

For a login item that survives moving the app, place `build/ClipBar.app` in `/Applications` before enabling **登录时启动**. `SMAppService.mainApp` may require approval in System Settings. A developer signing identity can be supplied with `CODESIGN_IDENTITY` when building; the default is an ad-hoc local signature.

History is stored under `~/Library/Application Support/ClipBar/`. It is local and not encrypted; use **清空** or pause monitoring before copying sensitive material. Full text/URL payloads and original PNG/TIFF image data are stored as separate files; the JSON index keeps only metadata and short text previews. Image rows use downsampled thumbnails.
