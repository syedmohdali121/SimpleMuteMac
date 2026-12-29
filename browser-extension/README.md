# SimpleMuteMac browser extension

Keeps the microphone button of a web meeting (Google Meet and others) in step with
[SimpleMuteMac](../README.md), the macOS microphone mute app. A Manifest V3 extension for
Chromium browsers: tested in Microsoft Edge; Chrome and Brave use the same code.

## How it talks to the app

```
Meeting tab (content/page.js) ⇄ service worker (background.js)
  ⇄ native messaging ⇄ SimpleMuteBridge (in the app bundle) ⇄ Unix socket ⇄ SimpleMuteMac
```

- **Native messaging, not the network.** SimpleMuteMac registers its relay,
  `SimpleMuteBridge`, with each browser it finds, for this extension's IDs only: the
  unpacked copy's, the Edge Add-ons copy's and the Chrome Web Store copy's
  (`BridgeEndpoint.copies`). The
  browser starts the relay when the extension connects. The relay passes messages, byte
  for byte, to the running app over a socket only this user can open; the app accepts
  only that relay.
- **Permissions:** `nativeMessaging`; `alarms`, to retry after the worker has gone idle
  with the app not running; and a content script on `https://meet.google.com/*` and
  `https://www.scaler.com/*` (there it acts only on a live class page) and
  `https://video.bosscoderacademy.com/*` (it keeps the app in step only in a session's
  room). No host
  permissions elsewhere, no storage, no network requests.
- **Who can talk to whom:** the browser starts the relay only for the IDs in the host
  manifest. The relay refuses any other origin, and talks only to a socket owned by the
  `SimpleMuteMac` in its own bundle, run by the same user. The app accepts only that relay
  (checked through the connection's audit token), and only once it has named an allowed
  origin. Out of scope: other programs running as the same user. They can start the relay
  themselves, but they could equally mute or unmute the device through CoreAudio.
- **The meeting page itself is not trusted.** Said here for Meet; the same holds on every
  site, with its own button and, where it has one, its own mute key. Page scripts, and any other extension allowed
  on `meet.google.com`, can click or edit Meet's button. A change to live therefore counts
  as the user's only after a real gesture on the microphone made while Meet showed muted:
  a trusted click (`event.isTrusted`, which scripts cannot set) on Meet's visible
  microphone button, the element actually under the pointer (or, for Enter or Space, the
  focused element), or a trusted ⌘D. It must come within 1 s (3 s on Bosscoder, whose
  button can be slow to show a click), and the next change Meet
  shows, however it is classified, uses it up. Otherwise a change to live
  is reported as an observation, which the app answers by muting Meet back to a muted
  microphone. A change to muted is always followed. A late click of the extension's own
  that lands against the newest command is clicked back. With more than one button
  labelled as the microphone, none is used. **Accepted risk:** a hostile script on the
  page can redress it (a transparent real button kept under the pointer) so that a click
  meant for something else is a trusted click on the microphone; that unmute is followed.
  Making Meet mute-only closes it, but was rejected as too costly for normal use. A device
  mute taken off from outside is never reopened on Meet's say-so (its live does not vouch
  for the device).
- **Protocol** (JSON, version 2; parsed strictly in `SimpleMuteCore/BridgeProtocol.swift`;
  an extension speaking another version is shown in Settings as needing a reload):
  - extension → app: `hello`; `state` (a tab's mute, with its join time, the serial of
    the last command it was given, and, from 1.1.0, its `site` and `releasesMic`: `first`,
    `inApp`, `command` or `seen`); `snapshot`
    (every tab, sent before any single tab's update after connecting); `left`; `bye`;
    `ack` (by request id); `checked`;
  - app → extension: `hello`, `setMute` (with its own request id and the app's serial),
    `cancel`, `check`.

## Sites

`lib/sites.js` has one entry per site: its hosts, how to find and read its microphone
button, what counts as being in a meeting, its own mute key if any, and whether it lets go
of the microphone while muted. `content/page.js` picks the entry for the page and does the
rest the same way everywhere.

- **Google Meet:** the microphone is the `button[data-is-muted]` labelled as the
  microphone, else the first one (the camera's has the attribute too). A meeting is a page
  with a *Leave call* button; the pre-join screen has none. ⌘D is its mute key.
- **The others:** described in their entries. A site that stops recording while muted sets
  `releasesMic`; its states carry it, and the app keeps the call going while such a tab is
  in its meeting.

**Adding a site:** an entry in `lib/sites.js`, its host in `manifest.json`, cases in
`tests/sites.test.js`, a stand-in page and script under `Tests/E2E/meet`, and the docs. A
new host is a new permission, so the store copy goes through review again.

## How it handles a meeting

`lib/mute-logic.js` holds every decision, free of the DOM, and is tested with Node.
`content/page.js` only reads and clicks the page. Worked out on Meet, as below; the same
rules apply to every site.
- **Commands are never a blind toggle.** The script reads Meet's button, clicks only if it
  shows otherwise, and reads it back. If Meet still shows otherwise, it clicks again, up to
  three times, then gives up. A click stays accounted for until Meet shows it, even after
  its command was superseded, cancelled or given up: a newer command changes the target
  behind it, and its repaint is never reported as a change made in Meet. A command that
  arrives just as a hidden tab becomes visible waits for the first fresh read. When the app
  lets a tab go (another tab or app is followed, the call ends, sync is off) it cancels
  that tab's latest command, answered or not, and the tab stops correcting toward it.
- **Hidden tab:** Meet takes a click but shows nothing until the tab is visible again. So
  the script goes by what it last read plus its own clicks, and once the tab is visible it
  reads the real state again. A site measured to keep its button current in a hidden tab
  (`currentWhileHidden`: Bosscoder) is read there as if it were visible.

## Develop

```bash
node --test browser-extension/tests/*.test.js
```

Load the folder unpacked (Extensions › Developer mode › Load unpacked). The `key` in
`manifest.json` pins the unpacked copy's ID to `geghhhjeichbmidiecodcecehlgndcbp`, one of
the IDs the app allows; each store assigns its own (`./ReleaseUtils/package-extension.sh`
leaves the `key` out). Reload the extension after changing it, then reload any meeting tab: Chromium does not
add a reloaded extension's content script to pages already open. The app bundles a copy of
this folder, with `version_name` stamped to the app's build, and keeps it at
`~/Library/Application Support/SimpleMuteMac/BrowserExtension`. Settings says when a
browser is still running an older copy. Meet is recognised by its English labels only.
