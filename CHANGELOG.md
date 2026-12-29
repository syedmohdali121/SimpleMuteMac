# Changelog

All notable changes to SimpleMuteMac are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html): a change that breaks how you
use it raises the major version, a new feature the minor version, and a fix the patch
version.

SimpleMuteMac began as a fork of [MacMute](https://github.com/TuanBT/MacMute) 1.2.9 by
TuanBT; its earlier history is in that repository.

## [Unreleased]

### Fixed
- In meetings in two apps at once: a mute made in one just as the other's meeting ended could
  be undone, leaving you live there with the microphone open. The app that takes over is no
  longer unmuted to match the microphone; if it shows muted, the microphone is muted. (#56)
- A microphone muted from outside SimpleMuteMac, by a headset button for example, could be
  opened again over a mute that Teams (behind another app) or Zoom was only about to show. They
  are now given two and one and a half seconds to show it before the microphone is opened, so
  one that really was live is heard again up to that much later. (#55)
- Bosscoder Academy, through the browser extension: an unmute the site takes over a second to
  show, as it may with a Bluetooth headset, was muted back. With its tab in the background, two
  quick presses of the shortcut could leave the site the opposite of the microphone, and a mute
  by the host only reached SimpleMuteMac once the tab was shown. (#43)

## [1.5.1] - 2026-12-29

### Fixed
- Muting inside Teams, Zoom or WhatsApp right after unmuting with the shortcut could be
  undone, leaving you live there with the microphone open. SimpleMuteMac took your mute for
  its own press having been lost, and pressed again. It now presses an unmute only once: if
  the app still shows muted, the microphone is muted too, with the mute tone. If you did mean
  to unmute, press the shortcut again. (#23)
- With a meeting organiser keeping you muted, the microphone no longer stays live under it.
- After following a mute made in Zoom or WhatsApp, the next press could reach them a second
  and a half late, and a short hold to talk not at all.
- A microphone that refuses a mute made inside a meeting app plays the error tone, not the
  mute tone.
- Teams could take back a mute made in it within about half a second of unmuting with the
  shortcut, going live again by itself with the microphone open. SimpleMuteMac now notices
  that mute almost at once and mutes the microphone, and for a second after it mutes Teams
  again if it goes live. Unmuting in Teams within that second is undone too. (#54)

## [1.5.0] - 2026-12-27

### Added
- **What's New**: after an update with something worth showing, a small window opens with
  the main changes in short, including those of versions you skipped. **See All Changes…**
  opens this changelog. It opens once, never at a silent launch at login, and also after
  updating with Homebrew or from a download.

### Changed
- Settings › About › What's new: **Show…** opens that window; it was a link to this
  changelog.

## [1.4.0] - 2026-12-18

### Added
- The browser extension is on the
  [Chrome Web Store](https://chromewebstore.google.com/detail/neaeglbopppmapihgpgbmmjfhhekiake),
  for Chrome and Brave. Settings › Meeting Apps › Browser extension › Install ›
  **Chrome Web Store** opens it in Chrome (or Brave); the store keeps it up to date, so
  Load unpacked is no longer needed there. Moving from the folder copy: remove it under
  Extensions first, then reload any open meeting tab.

### Fixed
- Settings named Google Chrome by a long temporary path ("/private/var/folders/…/Google
  Chrome") instead of "Google Chrome": Chrome now runs from a temporary copy of itself. It
  also kept Settings from noticing two copies of the extension in Chrome.

## [1.3.2] - 2026-12-18

### Changed
- The browser extension's Chrome Web Store copy can connect to the app, ready for when
  the listing is approved; Settings names it "Chrome Web Store". A store gives the
  extension its own ID, and the app only talks to the IDs it knows. Until the listing is
  live, Chrome and Brave keep using Install › From a Folder….

## [1.3.1] - 2026-12-09

### Fixed
- Checking for updates could fail with "GitHub answered HTTP 403." on a network whose
  GitHub API allowance was used up (60 requests an hour per network without signing in,
  shared by every device behind it). The check now downloads the latest release's signed
  update.json directly, which is not limited that way, and fetches the update from the
  release it names. When GitHub does limit a network, the message says so; another
  refusal says that instead. A check keeps and sends no cookies.
- A copy older than 1.3.1 still asks GitHub's API, so on such a network it may not find
  1.3.1 by itself: download it from
  [Releases](https://github.com/syedmohdali121/SimpleMuteMac/releases/latest), or run
  `brew upgrade --cask simplemutemac`.

## [1.3.0] - 2026-12-08

### Added
- Bosscoder Academy sessions are kept in step through the browser extension, like Google
  Meet and Scaler: the shortcut mutes or unmutes the session's own microphone button, a
  click on it or ⌘D mutes or unmutes the microphone, and a session joined muted holds the
  call, so the first press of the shortcut unmutes it. Tested live in a mentor session in
  Edge (teacher view); the student view is not tested yet. Needs extension 1.3.0: the copy
  from Install › From a Folder… until the Edge Add-ons copy is updated.

## [1.2.0] - 2026-12-07

### Added
- Settings › Meeting Apps › Browser extension: **Install** is a menu. **Edge Add-ons**
  opens the extension's store page in Microsoft Edge (only Edge can install from it);
  **From a Folder…** prepares the copy for the browser's Load unpacked, as Install… did,
  in Edge, Chrome, Brave or Chromium.
- The browser extension's status names the copy each browser runs, Edge Add-ons or from a
  folder, including in the reminder to reload it after an update, and notes when a browser
  has both connected: in one profile both act on every meeting tab.

### Removed
- Arc, which is no longer actively developed. SimpleMuteMac no longer registers its browser
  bridge with Arc and removes the one an earlier version put there, saying so once, so the
  extension stops reaching the app from Arc. Muting the microphone still works there.

## [1.1.0] - 2026-12-02

### Added
- A second web meeting site is kept in step through the browser extension, like Google
  Meet: the shortcut mutes or unmutes the site's own microphone button, and a click on it
  mutes or unmutes the microphone.
- Sites that stop using the microphone while muted: a meeting on one keeps the call going
  on its own. The icon and the mute stay, joining muted starts the call, and leaving ends
  it.

### Changed
- Google Meet sync is now **Web meetings** in Settings, one switch for every supported site.
  The extension keeps a table of sites, so more can be added the same way. The menu names
  the site.

## [1.0.3] - 2026-12-02

### Added
- Install with Homebrew: `brew install --cask syedmohdali121/tap/simplemutemac`. The cask
  is in SimpleMuteMac's own tap, opens without the quarantine step, and is updated with
  every release.

### Fixed
- The log's ⚠︎ mismatch lines now judge a microphone silent the way the menu bar icon
  does, by every input channel and every device inside an aggregate, so the log no longer
  says "silent while live" (or "live while muted") where the icon rightly does not.

## [1.0.2] - 2026-12-01

### Fixed
- Updates keep Accessibility and Input Monitoring. Releases are now signed with
  SimpleMuteMac's own certificate, the same every time, so macOS recognises each new version
  as the same app. Updating to 1.0.2 asks one last time; after that, never again.

## [1.0.1] - 2026-12-01

### Fixed
- The Google Meet extension from the Microsoft Edge Add-ons store can connect to the app.
  Until now only the copy installed with **Load unpacked** could, as a store gives the
  extension its own ID.
- A browser opened for the first time after SimpleMuteMac started can reach it too: the
  extension's connection is set up when the browser starts, not only when SimpleMuteMac
  does.

## [1.0.0] - 2026-12-01

The first public release. 0.8.0 and 0.9.0 were never published as downloads; what they
added is listed under them below and arrives here for anyone coming from 0.7.0.

### Added
- **Updates from inside the app** (0.8.0): a daily check, a signed download, and
  **Install and Relaunch** when no microphone is in use.
- **Report a problem** (0.9.0): a diagnostics zip of the span you choose, with personal
  details taken out where they can be found, and a new GitHub issue to attach it to.
- **Verbose logging** (0.9.0), and one log file per launch kept for a week.
- `CONTRIBUTING.md` and `SECURITY.md`; a Known limitations section and an architecture
  overview in the README; a refreshed web page.

### Changed
- The repository is public, so update checks work (they failed while it was private).

## [0.9.0] - 2026-11-30 (not published as a download; included in 1.0.0)

### Added
- **Report a problem** in Settings › Troubleshooting saves a diagnostics zip covering the
  span you choose (last hour, today, the last 3 days, or everything kept). Then **Show Zip**
  and **Open Issue…** open it in Finder and a new GitHub issue with your version filled
  in. The zip holds the log for that span, the launch details from before it, and a
  summary of your settings, permissions, meeting apps and devices. Your home folder, your
  name and Bluetooth addresses are taken out where they can be found.
- **Verbose logging** in Settings › Troubleshooting: lists every input device after each
  change, for reproducing a problem. It switches itself off after a day.
- Errors (a mute that would not hold, a shortcut that could not be registered, a meeting
  app that would not follow) also go to the macOS system log, so they show in Console, as a
  fixed description without device names or paths; the details stay in the log file.

### Changed
- One log file per launch in `~/Library/Logs/SimpleMuteMac`. Files last written over a week ago go,
  and the oldest go once they pass 20 MB together; a launch that runs for weeks moves to a
  new file every 5 MB. The old `SimpleMuteMac.log` files age out the same way.
- After a press, the log has one line about the microphones in use instead of every
  input device. Every device is still listed at launch, on wake, when the devices change
  (now also with nothing recording), when it cannot be read which are in use, and whenever
  one does not match the app (⚠︎). A reading overtaken by a quick mute and unmute says so.
- Log lines carry their UTC offset, so an export stays in order when clocks change.
- Internal timing lines (`persist`, `sound: queued`) are written only with verbose logging.
- The end-to-end tests log to `dist/e2e/logs/`, no longer into your own logs, and their
  verbose logging switch no longer touches yours.

## [0.8.0] - 2026-11-30 (not published as a download; included in 1.0.0)

### Added
- Updates from inside the app. SimpleMuteMac checks GitHub once a day (on by default;
  **Settings › About › Automatically check for updates**), or when you click **Check Now**,
  and downloads a newer release in the background. A blue dot on the icon says it is ready
  until you open the menu. **Install and Relaunch**, in the menu or in Settings › About,
  installs it, never while a microphone is in use or a mute is on.
- Only a release signed with SimpleMuteMac's update key is installed, and only if the
  download matches it exactly and unpacks to exactly the app that was signed for. The
  version you had is kept until the new one has started, and put back if anything fails.
  The key stays on the maintainer's Mac; releases are signed there, not on GitHub.
- After an update, Settings opens on **About** ("Updated to …"), or on **Permissions** with
  a note if macOS stopped allowing Accessibility or Input Monitoring.
- Releases publish `update.json` and its signature alongside the `.dmg`, `.zip` and `.pkg`:
  `release.yml` only creates a draft with the notes, and `ReleaseUtils/publish-update.sh`
  builds every file from the tagged commit on the maintainer's Mac, signs it, and publishes it.

## [0.7.0] - 2026-11-30

### Added
- An amber icon: muted, but a microphone in use does not confirm it is silent (it ignores
  the mute, or its mute cannot be read). The menu names it. Red now means every
  microphone in use confirms the mute.
- A yellow dot on the icon when the shortcut or the single key stops working (another app
  took the shortcut, Input Monitoring was turned off, macOS stopped watching the key),
  shown even with nothing listening until you open the menu. The menu says what is wrong,
  with **Fix in Settings…**.
- An end-to-end test suite, `./e2e.sh`, run on a real Mac: real key presses, the audio that
  actually arrives, crashes, Google Meet in a test browser, and solo Zoom and Teams
  meetings.

### Changed
- The browser extension's icon fills its space like other extensions' icons, instead of
  keeping the macOS app icon's margin.

### Fixed
- Relaunched in the middle of a call after a crash while muted, SimpleMuteMac unmuted the
  microphone without being asked. It now comes back muted; the shortcut unmutes as usual.
- A headset or virtual device only playing sound (music, a notification) no longer counts
  as a microphone in use, so the icon no longer shows a live mic for it (macOS 14 and
  later).
- An aggregate device (Audio MIDI Setup) around a muted microphone is shown as muted, not
  unconfirmed.
- Google Meet: muting in Meet just after a shortcut unmute, while SimpleMuteMac was still
  checking that Meet followed, could be undone. Your click or ⌘D now wins.
- A microphone muted by zeroing its input level is noticed when something raises it again.

## [0.6.0] - 2026-11-29

### Added
- Google Meet, through a new browser extension for Chromium browsers (tested in Edge):
  SimpleMuteMac presses Meet's microphone button when you mute or unmute, only if Meet
  shows otherwise, and follows a mute or unmute made in Meet (its button or ⌘D). With the
  Meet tab in the background, presses still land and are checked once the tab is in front.
  An unmute in Meet is followed only right after a real click on Meet's microphone button
  or ⌘D, so a script on the page, or another extension, cannot unmute the microphone
  through it. (Unmuting from Meet's "You're muted" pop-up is not followed: Meet is muted
  back to match.)
- Settings › Meeting Apps › Browser: a Google Meet switch, on, and the browser extension's
  status, with **Install…** to add it (Load unpacked; Edge Add-ons at the public launch).
- The extension reaches the app through the browser's native messaging and a relay in the
  app bundle (`SimpleMuteBridge`), over a socket only this user can open. The app accepts
  only that relay, introduced for the SimpleMuteMac extension; the relay talks only to the
  app it came with. No network, no open port. The extension asks for native messaging and
  alarms (to reconnect when the app starts later), on meet.google.com only.

### Changed
- A microphone muted by something else during a live Google Meet call stays muted, as
  for WhatsApp: Meet ignores the device's mute.

## [0.5.0] - 2026-11-28

### Added
- WhatsApp: in a 1:1 voice or video call, SimpleMuteMac presses WhatsApp's **Call › Mute
  Microphone** when you mute or unmute, without opening the menu or bringing WhatsApp
  forward, and follows a mute or unmute made inside WhatsApp.
- Settings › Meeting Apps: a WhatsApp switch, on, alongside Teams and Zoom.
- A microphone muted by something else during a live WhatsApp call stays muted: WhatsApp
  ignores the device's mute, so its showing live is no reason to undo it.

### Changed
- With calls in more than one of Teams, Zoom and WhatsApp, the one SimpleMuteMac noticed
  joining most recently is kept in step, as before with two.

## [0.4.1] - 2026-11-27

### Fixed
- The app icon no longer has a light rim along its bottom and sides. It showed in the
  README on GitHub's dark theme, in the Dock and in Finder (#7). The icon is now drawn as a
  vector (`Resources/AppIcon.svg`) with flat colours, so every size is sharp and its edge
  is clean.
- The landing page and its favicon show the current app icon instead of MacMute's.

## [0.4.0] - 2026-11-27

### Added
- Zoom: SimpleMuteMac presses Zoom's **Meeting › Mute audio** / **Unmute audio** when you
  mute or unmute, without opening the menu or bringing Zoom forward, and follows a mute
  or unmute made inside Zoom.
- Settings › Meeting Apps: a switch each for Teams and Zoom, both on, showing whether each
  is running or in a meeting.
- The menu says which meeting app you are in a meeting in, and whether it shows the same
  mute as the microphone.

### Changed
- With Teams and Zoom both in a meeting, only the one that joined most recently is kept in
  step; the microphone mute still covers both. When its meeting ends, the other app is
  matched to the microphone and kept in step again.
- A meeting that joins live while you are muted is now muted to match, rather than
  unmuting you.
- An app showing live is followed only if it was seen muted first; a "live" that was
  never preceded by a mute, such as a press that never reached the app, keeps the mute
  and plays the mute tone.
- The welcome's step 4 and Settings › Permissions now say "meeting app sync" (Teams and
  Zoom).

### Fixed
- Teams that follows the microphone's mute by itself — in one direction only, as Teams
  26289 does — is no longer pressed on top of that and flipped back to live.

## [0.3.1] - 2026-11-27

### Changed
- Internal: keeping Teams' mute in step with the microphone now goes through a general
  sync engine with one adapter per meeting app, ready for Zoom. Teams behaves exactly as
  before. The log now says what made each mute (shortcut, single key, menu, a hold).

## [0.3.0] - 2026-11-27

### Added
- A welcome window the first time the app is opened by hand, shown once, including to
  anyone upgrading to this version: the shortcut, an optional single key, Launch at
  Login and Teams sync, each optional. Show it again from Settings › General.
- Settings › Sound: the feedback sound, with a preview (the menu's Sound submenu
  stays).
- Settings › Permissions: whether Input Monitoring and Accessibility are allowed, with a
  button for each.
- Settings › About: version, source code, changelog and license. Checking for
  updates is shown as coming soon.

### Changed
- Settings is now a window with a sidebar, like System Settings: General (keys, Hold to
  Talk, Launch at Login), Sound, Permissions, Troubleshooting and About. Like System
  Settings it has a fixed width and only its height can change. It remembers its height
  and the last pane, and opens on a pane that needs attention, marked with an orange dot.
- Longer explanations moved behind ⓘ buttons; warnings only appear when something needs
  fixing.
- Accessibility is no longer requested at launch: the welcome and Settings › Permissions
  ask for it when you choose Teams sync.
- The menu's About SimpleMuteMac opens Settings › About, and Grant Accessibility Access…
  opens Settings › Permissions.
- The license is now included inside the app.

### Fixed
- Opening the app again from Spotlight or Finder left it last in ⌘Tab.
- Allow… for Teams sync puts SimpleMuteMac back in the Accessibility list after an entry
  left by an older build was removed; Settings › Permissions explains that case.
- Accessibility granted during a call starts Teams sync straight away, rather than at
  the next call.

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

[Unreleased]: https://github.com/syedmohdali121/SimpleMuteMac/compare/v0.8.0...HEAD
[0.8.0]: https://github.com/syedmohdali121/SimpleMuteMac/compare/v0.7.0...v0.8.0
[0.7.0]: https://github.com/syedmohdali121/SimpleMuteMac/compare/v0.6.0...v0.7.0
[0.6.0]: https://github.com/syedmohdali121/SimpleMuteMac/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/syedmohdali121/SimpleMuteMac/compare/v0.4.1...v0.5.0
[0.4.1]: https://github.com/syedmohdali121/SimpleMuteMac/compare/v0.4.0...v0.4.1
[0.4.0]: https://github.com/syedmohdali121/SimpleMuteMac/compare/v0.3.1...v0.4.0
[0.3.1]: https://github.com/syedmohdali121/SimpleMuteMac/compare/v0.3.0...v0.3.1
[0.3.0]: https://github.com/syedmohdali121/SimpleMuteMac/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/syedmohdali121/SimpleMuteMac/compare/4be0879...v0.2.0
[0.1.0]: https://github.com/syedmohdali121/SimpleMuteMac/tree/4be0879
