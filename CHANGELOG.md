# Changelog

All notable changes to moread are documented in this file.

## [1.4.0] - 2026-12-03

### Changed
- Upgraded minimum deployment target to macOS 15 and migrated all Settings views to MudsUI v0.3.0 with APCA light/dark typography and 720pt reading measure.
- Adopted single-source `VERSION` file and git-commit-derived build number in `scripts/package.sh`.

### Fixed
- Replaced high-frequency polling timers and 345k-pixel full sorting with event-driven lifecycles and tiny-grid contrast sampling.
- Added pagination/chapter LRU caching, corrupt `library.json` quarantine recovery, import rollback cleanup, and dynamic About version reading.
