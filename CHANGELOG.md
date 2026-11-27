# Changelog

All notable changes to SimpleMuteMac are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html): until 1.0.0, a new feature
raises the minor version and a fix raises the patch version.

SimpleMuteMac began as a fork of [MacMute](https://github.com/TuanBT/MacMute) 1.2.9 by
TuanBT; its earlier history is in that repository.

## [Unreleased]

## [0.2.0] - 2026-11-27

### Added
- Single-key mute: tap Right Option or Right Command on its own to mute or unmute, as
  well as the shortcut. Used with another key, a click, a drag, a scroll or a media key
  it stays an ordinary modifier and does not toggle mute. Off by default.
- Hold to Talk for the single key, as its own option, off by default. Once a hold has
  started, pressing another key does not end it; letting go does.
- Input Monitoring is explained before macOS asks, and only requested when a single key
  is chosen. The shortcut keeps working without it.
- Settings shows a warning when the shortcut could not be registered.
- Developers: `ReleaseUtils/make-local-signing-identity.sh` creates a local signing
  identity so macOS permissions survive rebuilds; release packaging always signs ad-hoc.

### Fixed
- The Settings window was placed last in ⌘Tab after opening.

## [0.1.0] - 2026-11-26

### Added
- The menu bar icon only appears while an app is using the microphone, or while
  something is still muted.
- When a call ends, the mute it left behind is cleared about five seconds after macOS
  confirms nothing is using the microphone. A device that was already muted before the
  call stays muted, and so does a mute set after the call ended.
- Opening the app again, from Spotlight or a second launch, brings up Settings.
- Settings is a normal window, with a Dock icon only while it is open, a Change
  Shortcut button, Launch at Login and Quit.
- Own app icon and name.

### Changed
- Renamed from MacMute to SimpleMuteMac, with its own bundle identifier.

[Unreleased]: https://github.com/syedmohdali121/SimpleMuteMac/compare/v0.2.0...HEAD
[0.2.0]: https://github.com/syedmohdali121/SimpleMuteMac/compare/4be0879...v0.2.0
[0.1.0]: https://github.com/syedmohdali121/SimpleMuteMac/tree/4be0879
