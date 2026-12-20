# Changelog

All notable changes to Mread (formerly moread / MudsReader) are documented in this file.

## [1.4.4] - 2026-12-20

### Fixed
- Eliminated import rollback race by flushing a candidate library snapshot before mutating `state.books` and discarding stale rollback snapshots.
- Expanded XHTML named entity decoding to the standard HTML4/XHTML entity table with an entity-free fast path.
- Prevented empty-library launches with `StealthMode` enabled from opening an empty borderless stealth window.
- Gated local and global `←+→` visibility chord tracking on unmodified arrow keys and surfaced Accessibility trust status and authorization in Settings.
- Switched right-click menus to live dynamic providers so screen-permission status and Quit items stay accurate.
- Guarded `.scrolling` 0-glyph layout access and tiny-height pagination against crashes and dropped text.
- Resolved AppKit `CGColor` tokens inside `effectiveAppearance`, synced `ChapterPicker` on appearance updates, and replaced `AppleInterfaceThemeChangedNotification` with KVO on `NSApp.effectiveAppearance`.
- Hardened EPUB parsing (`<nav>` href reset, per-`<EncryptedData>` DRM checks, first non-empty NCX labels, resilient cover paths, primary `<dc:title>` and `" / "`-joined `<dc:creator>`, zip-bomb uncompressed size cap) and clamped book chapter indices on load/switch.
- Fixed keyboard and panel routing (`⌘F` reveal when hidden/concealed, `⌘W` closing active auxiliary windows, `Esc` closing `ChapterTable`, `ChapterPicker`, and Settings).

### Improved
- Completed `Mread` display branding across UI chrome, menus, About panel, hover toolbar, and docs while keeping `MudsReader` / `com.muds.reader` intact.
- Polished normal window header spacing, title truncation, empty-state `.primary` CTA hierarchy, effective `"留白"` margin adjustments across desktop widths, MudsUI controls/focus borders, Settings preview/status layout, `HoverToolbar` hit targets and non-adaptive backdrop, and `ChapterPicker` placement, `#N` numbering, and empty-filter state.
- Reduced idle CPU and improved accessibility: zero-Task pointer neighborhood filtering, paused `BackgroundContrast` timer on permission/occlusion/sleep, Reduce Motion support, and VoiceOver reading-text passthrough.

## [1.4.3] - 2026-12-20

### Improved
- Jump to a chapter by typing its one-based number with a # prefix in either chapter picker. Search title words in any order.
- Reuse the visible text offset and chapter length during scrolling and skip redundant label updates.

## [1.4.2] - 2026-12-13

### Changed
- Upgraded `Mread` app icon to Option A high-readability bold-marker + warm-white hand-filled style on richer dusty-rose paper.

## [1.4.1] - 2026-12-13

### Changed
- Rebranded user-facing display name to `Mread` (`CFBundleDisplayName`, `CFBundleName`, localized `InfoPlist.strings`) and adopted the unified M-series V1 hand-doodled blush-linen paper icon (`Resources/AppIcon.icns`), while preserving `com.muds.reader` bundle ID, signing identity, `MudsReader` binary, and existing book library.

## [1.4.0] - 2026-12-03

### Changed
- Upgraded minimum deployment target to macOS 15 and migrated all Settings views to MudsUI v0.3.0 with APCA light/dark typography and 720pt reading measure.
- Adopted single-source `VERSION` file and git-commit-derived build number in `scripts/package.sh`.

### Fixed
- Replaced high-frequency polling timers and 345k-pixel full sorting with event-driven lifecycles and tiny-grid contrast sampling.
- Added pagination/chapter LRU caching, corrupt `library.json` quarantine recovery, import rollback cleanup, and dynamic About version reading.
