# SimpleMuteMac browser extension

Keeps Google Meet's own microphone button in step with
[SimpleMuteMac](../README.md), the macOS microphone mute app. A Manifest V3 extension for
Chromium browsers: tested in Microsoft Edge; Chrome, Brave and Arc use the same code.

## How it talks to the app

```
Meet tab (content/meet.js) ⇄ service worker (background.js)
  ⇄ native messaging ⇄ SimpleMuteBridge (in the app bundle) ⇄ Unix socket ⇄ SimpleMuteMac
```

- **Native messaging, not the network.** SimpleMuteMac registers its relay,
  `SimpleMuteBridge`, with each browser it finds, for this extension's ID only. The
  browser starts the relay when the extension connects. The relay passes messages, byte
  for byte, to the running app over a socket only this user can open; the app accepts
  only that relay.
- **Permissions:** `nativeMessaging`, and a content script on `https://meet.google.com/*`.
  No host permissions elsewhere, no storage, no network requests.
- **Protocol** (JSON, version 1; parsed strictly in `SimpleMuteCore/BridgeProtocol.swift`):
  - extension → app: `hello`, `state` (a tab's mute: `first`, `inApp` or `command`), `left`,
    `bye`, `ack`, `checked`;
  - app → extension: `hello`, `setMute`, `cancel`, `check`, `resync`.

## How it handles Meet

`lib/meet-logic.js` holds every decision, free of the DOM, and is tested with Node.
`content/meet.js` only reads and clicks the page.

- The microphone is the `button[data-is-muted]` labelled as the microphone, else the
  first one (the camera's has the attribute too). A meeting is a page with a *Leave call*
  button; the pre-join screen has none.
- **Commands are never a blind toggle.** The script reads Meet's button, clicks only if it
  shows otherwise, and reads it back. If Meet still shows otherwise, it clicks again, up to
  three times, then gives up.
- **Hidden tab:** Meet takes a click but shows nothing until the tab is visible again. So
  the script goes by what it last read plus its own clicks, and once the tab is visible it
  reads the real state again.

## Develop

```bash
node --test browser-extension/tests
```

Load the folder unpacked (Extensions › Developer mode › Load unpacked). The `key` in
`manifest.json` pins its ID to `geghhhjeichbmidiecodcecehlgndcbp`, which is the ID the app
allows. Reload the extension after changing it. The app bundles a copy of this folder and
keeps it at `~/Library/Application Support/SimpleMuteMac/BrowserExtension`.
