# Changelog

All notable changes to Mread (formerly moread / MudsReader) are documented in this file.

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
