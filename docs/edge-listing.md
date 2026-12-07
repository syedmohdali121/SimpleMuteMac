# Edge Add-ons listing (maintainer notes)

Text and details for submitting the browser extension in
[Microsoft Partner Center](https://partner.microsoft.com/dashboard/microsoftedge/overview).
Not linked from the site.

**Package:** `./ReleaseUtils/package-extension.sh` → `dist/SimpleMuteMac-extension-<version>.zip`.

**Extension ID:** Edge assigns the ID when the product is created, before publishing (Partner
Center › Extension overview › Extension identity › CRX ID). The Edge one,
`dpmnjppcjnhkegcndjiokmhlefbkadel`, is in `BridgeEndpoint.extensionIDs` from 1.0.1; publish
an app release with a store's ID before submitting there, so reviewers can test it.

**Live:** <https://microsoftedge.microsoft.com/addons/detail/dpmnjppcjnhkegcndjiokmhlefbkadel>
since 2026-12-07, version 1.0.0 (Google Meet only); the README's Google Meet instructions
point there. Its manifest version is the app's `VERSION` at packaging, so an update
carrying the site table is 1.1.0. The live version:
`curl -s https://microsoftedge.microsoft.com/addons/getproductdetailsbycrxid/dpmnjppcjnhkegcndjiokmhlefbkadel`
(`version`). When an update with every site is live, drop "Google Meet only" from the
README (Google Meet, and Known limitations).

## Listing

As submitted for 1.1.0 (the live 1.0.0 listing names Google Meet only).

- **Name:** SimpleMuteMac
- **Category:** Productivity
- **Short description:** Keeps the mute of Google Meet and other web meetings in step with
  SimpleMuteMac, the macOS mic mute app. (The manifest's description: Chromium allows 132
  characters.)
- **Description:**

  > Press one shortcut anywhere on your Mac to mute your microphone, and see Google Meet or
  > your other web meetings show you muted too.
  >
  > This extension is the web meetings half of SimpleMuteMac, a free, open-source macOS menu
  > bar app that mutes your microphone from any app. SimpleMuteMac mutes the device
  > itself; the extension presses the meeting's own microphone button so the other
  > participants see you muted, and follows a mute you make there (its button, or ⌘D in
  > Meet) back to the app.
  >
  > It needs the SimpleMuteMac app (macOS 13 or later), from
  > https://github.com/syedmohdali121/SimpleMuteMac. Without it, the extension does
  > nothing.
  >
  > Private by design: the extension runs only on the meeting sites it supports and talks only to
  > SimpleMuteMac on the same Mac, through the browser's native messaging. It makes no
  > network requests, collects nothing and stores nothing.

- **Website:** https://syedmohdali121.github.io/SimpleMuteMac/
- **Support:** https://github.com/syedmohdali121/SimpleMuteMac/issues
- **Privacy policy:** https://syedmohdali121.github.io/SimpleMuteMac/privacy.html
- **Screenshots:** `assets/edge-store/screenshot-*.png`, 1280×800, uploaded in their
  numbered order (Meeting Apps settings, the menu, General settings).
- **Store logo:** `assets/edge-store/logo-300.png`, 300×300.

  Both come from `./ReleaseUtils/make-store-images.sh`, which centres each
  `docs/images` screenshot on a dark backdrop and draws the logo from the vector icon;
  rerun it after those screenshots change.

## Notes for certification

Partner Center requires these with every submission (under 2,000 characters). As sent with
1.1.0 (paste the block as is); update the "What's new" paragraph for each version.

```text
What's new in 1.1.0: live classes on www.scaler.com, alongside Google Meet. It works the same way as on Meet: the content script finds the site's microphone button, reads whether it is muted, and presses it when the SimpleMuteMac app asks. On Scaler it acts only on a live class page (/meetings/i/<id>/live) and does nothing on other Scaler pages. No other permission changes.

Dependency: this extension is the companion to SimpleMuteMac, a free, open-source macOS menu bar app (macOS 13 or later, Apple silicon, version 1.1.0 or later): https://github.com/syedmohdali121/SimpleMuteMac (or: brew install --cask syedmohdali121/tap/simplemutemac). It talks only to the app, through native messaging. It makes no network requests and collects and stores nothing. On Windows, or on a Mac without the app, the popup says SimpleMuteMac is not running or not set up and the extension does nothing. That is expected.

To test with Google Meet (no test account needed, any Google account works):
1. Install and open SimpleMuteMac. In its Settings > Meeting Apps, Web meetings is on by default.
2. Install this extension in Edge and reload any open Meet tab. The popup shows "Connected to SimpleMuteMac".
3. Start a meeting at https://meet.google.com/new.
4. Press Control-Option-Command-M from any app: Meet's microphone button turns muted. Press it again to unmute.
5. Click Meet's microphone button (or press Cmd-D in Meet): the app's menu bar icon follows.

Scaler: live classes need a Scaler account enrolled in a course, which we cannot provide. Scaler goes through the same code as Meet and is covered by the unit tests in browser-extension/tests in the repository.
```

## Permission justifications

- **nativeMessaging:** to talk to the SimpleMuteMac app on the same Mac. That is the
  extension's whole purpose; it has no other channel.
- **alarms:** to try reconnecting to the app after the browser has put the extension's
  service worker to sleep, for when SimpleMuteMac starts after the browser.
- **Content scripts on https://meet.google.com/\* and https://www.scaler.com/\***: to read
  and press the meeting's microphone button (on Scaler, only on a live class page). They run
  on no other site.

## Updates

- **1.1.0:** adds the `www.scaler.com` content script, a new site permission, so
  it goes through review again. The first listing is approved (live 2026-12-07), so it can
  be submitted now (`dist/SimpleMuteMac-extension-1.1.0.zip`), with the notes: "Adds live classes on www.scaler.com alongside Google Meet: the same
  microphone button, read and pressed the same way."
