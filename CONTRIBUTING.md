# Contributing to SimpleMuteMac

Thanks for helping. Bug reports, fixes and new ideas are all welcome.

## Reporting a bug

Check the [open issues](https://github.com/syedmohdali121/SimpleMuteMac/issues) first; if
it is there, add what you saw to it. Otherwise open **Settings › Troubleshooting**, choose a span that covers when it happened, click
**Save Zip**, then **Open Issue…**, and attach the zip to the issue it opens. Say what
happened, when, and what you expected. The zip has the log for that span and your settings,
with your home folder, your name and Bluetooth addresses taken out where they can be found;
look it over before posting.

For a security problem, don't open an issue: see [SECURITY.md](SECURITY.md).

## Picking something to work on

[Open issues](https://github.com/syedmohdali121/SimpleMuteMac/issues) are labelled by area:
`meeting-sync`, `browser-extension`, `audio-devices` and `e2e-tests`; `good first issue`
marks small ones. Anything labelled `deferred` needs a design first, so comment on the issue
before starting.

## Building and testing

You need macOS 13 or later and Xcode's command line tools (Swift 5.9 or later). No Apple
Developer account is needed.

```bash
swift test                                      # unit tests (SimpleMuteCore)
node --test browser-extension/tests/*.test.js   # the extension's logic
./build.sh                                      # dist/SimpleMuteMac.app
```

CI runs once per pull request, when it is marked ready for review (and again for pushes after
that), and on every push to `main`. While a pull request is a draft, CI does not run.
- **`test`**, on Linux, is required to merge: the extension's tests and the unit tests, except
  the few that check update signatures and hashes, which need a Mac.
- **`build`**, on a Mac, runs all three. It is not required, as GitHub can take many minutes to
  find a free Mac, and cancels the job after 15. A red `build` that says no runner was acquired
  is only that; re-run it. Any other failure is real.

`SimpleMuteCore` and its tests therefore have to build on Linux too: put anything Apple-only
behind `#if canImport(…)`.

`./check.sh` does what `build` does on your own Mac, from a fresh clone of the current commit,
so a file you forgot to commit shows. The maintainer runs it before merging.

**End-to-end tests.** `./e2e.sh` runs the app for real on your Mac: real key presses,
audio actually recorded from the microphone, meetings in stand-ins for Zoom and Teams (the
real apps with `--real`), and web meetings (Google Meet and another site) in Playwright's Chromium. It won't start while a
microphone is in use. It quits a running SimpleMuteMac, and opens the same copy again
afterwards. Permissions:
- your terminal needs **Microphone** and **Accessibility**;
- the test build (`dist/e2e/SimpleMuteMac.app`) is a separate app to macOS. It needs its
  own **Accessibility** for the Zoom and Teams scenarios, and **Input Monitoring** for the
  single key; without them those scenarios are skipped or fail.

See [Tests/E2E/README.md](Tests/E2E/README.md). `./e2e.sh --list` shows the scenarios, and
`./e2e.sh <scenario>` runs only those. Before a pull request, run `./e2e.sh --changed`, which
picks the ones your change can affect; the full suite, with the real Zoom and Teams, runs
before a release.

**Permissions while developing.** Each ad-hoc build is a new app to macOS, so Accessibility
and Input Monitoring have to be granted again after every rebuild. Create a local signing
identity once to avoid that (it never leaves your Mac):
`./ReleaseUtils/make-local-signing-identity.sh`.

## Where things are

| Path | What it holds |
|---|---|
| `Sources/SimpleMuteCore` | The decisions: the mute engine, meeting sync coordination, shortcut rules, update checks. No CoreAudio or AppKit, so it is unit-tested. |
| `Sources/SimpleMuteMac` | The app: CoreAudio devices (`AudioController`), menu bar and Settings, meeting app adapters (`Sync/`), the updater, logging and diagnostics. |
| `Sources/SimpleMuteBridge` | The native messaging host that relays the browser extension to the app. |
| `browser-extension/` | The web meetings extension (Manifest V3): one entry per site in `lib/sites.js`. See its [README](browser-extension/README.md). |
| `Tests/SimpleMuteCoreTests` | Unit tests. |
| `Tests/E2E` | The end-to-end harness and the stand-in meeting pages. |
| `ReleaseUtils/` | Packaging and release signing. |

Logic that can be tested without a device belongs in `SimpleMuteCore`, with tests.

## Pull requests

**The flow.** CI runs once per pull request, after review:

1. Open it as a draft: `gh pr create --draft …`.
2. Ask Copilot to review it, once: `gh pr edit <N> --add-reviewer "@copilot"`.
3. Fix its comments in one commit and push; reply to each thread with the fix and
   resolve it. No CI runs while it is a draft.
4. Mark it ready: `gh pr ready <N>`. This starts the one CI run.
5. Run `./check.sh`, then merge (squash) once CI's `test` is green and the maintainer approves.

- One change per pull request, with tests for what it adds or fixes.
- Update `CHANGELOG.md` under **Unreleased** ([Keep a Changelog](https://keepachangelog.com)).
  Write it for users: what changed for them, not how.
- Update the README when behaviour you can see changes.
- Leave `VERSION` and `BUILD` alone: a merged pull request is not a release. It waits on
  `main` until the next one (see [Releasing](#releasing-maintainer)).
- `main` is always good enough to release. Anything half-finished stays in its pull request.
- Keep comments to what the code can't say: why, and what was measured.

## Releasing (maintainer)

Changes collect on `main` and go out together, so nobody gets an update for every fix:

- **When:** a feature is ready, or about every two weeks if fixes are waiting.
- **At once:** a security problem, a crash, or anything that lets people be heard while they
  think they are muted. It goes out with whatever else is on `main`.

A release starts with its own small pull request, which:

1. sets `VERSION` ([Semantic Versioning](https://semver.org): fixes only raise the last number,
   a feature the middle one) and raises `BUILD` by one, and the version in `docs/index.html`;
2. turns **Unreleased** in `CHANGELOG.md` into that version, with the date;
3. adds the version to `Resources/WhatsNew.json`, the short notes the app shows after an
   update: one to four points, or `"points": []` for a release with nothing worth opening a
   window for. The unit tests fail without an entry.

Run the full `./e2e.sh --real` on it. Once it is merged:

Tag `vX.Y.Z` on `main`; the Release workflow checks the tag against `VERSION` and
`CHANGELOG.md` and leaves a draft. Then, on the Mac holding the update key,
`./ReleaseUtils/publish-update.sh vX.Y.Z` builds, signs and publishes it. The app is signed
with the "SimpleMuteMac Release Signing" certificate (created once with
`ReleaseUtils/make-release-signing-identity.sh`), the same for every release so macOS keeps
users' permissions across updates; the update manifest is signed with the separate update
key. It then points the Homebrew cask in
[syedmohdali121/homebrew-tap](https://github.com/syedmohdali121/homebrew-tap) at the new dmg
(`ReleaseUtils/update-homebrew-tap.sh`; `SKIP_TAP=1` skips it).

## Credit

SimpleMuteMac began as a fork of [MacMute](https://github.com/TuanBT/MacMute) by TuanBT,
used under the MIT License; its copyright notice is kept in [LICENSE](LICENSE).
