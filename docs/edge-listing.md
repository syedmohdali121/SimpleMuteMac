# Edge Add-ons listing (maintainer notes)

Text and details for submitting the browser extension in
[Microsoft Partner Center](https://partner.microsoft.com/dashboard/microsoftedge/overview).
Not linked from the site.

**Package:** `./ReleaseUtils/package-extension.sh` → `dist/SimpleMuteMac-extension-<version>.zip`.

**Extension ID:** Edge assigns the ID when the product is created, before publishing (Partner
Center › Extension overview › Extension identity › CRX ID). The Edge one,
`dpmnjppcjnhkegcndjiokmhlefbkadel`, is in `BridgeEndpoint.extensionIDs` from 1.0.1; publish
an app release with a store's ID before submitting there, so reviewers can test it. Once the
listing is live, point the README's Google Meet instructions at the store.

## Listing

- **Name:** SimpleMuteMac
- **Category:** Productivity
- **Short description:** Keeps Google Meet's mute in step with SimpleMuteMac, the macOS
  microphone mute app. Talks only to the app on this Mac.
- **Description:**

  > Press one shortcut anywhere on your Mac to mute your microphone, and see Google Meet
  > show you muted too.
  >
  > This extension is the Google Meet half of SimpleMuteMac, a free, open-source macOS menu
  > bar app that mutes your microphone from any app. SimpleMuteMac mutes the device
  > itself; the extension presses Meet's own microphone button so the other participants
  > see you muted, and follows a mute you make in Meet (its button or ⌘D) back to the app.
  >
  > It needs the SimpleMuteMac app (macOS 13 or later), from
  > https://github.com/syedmohdali121/SimpleMuteMac. Without it, the extension does
  > nothing.
  >
  > Private by design: the extension runs only on meet.google.com and talks only to
  > SimpleMuteMac on the same Mac, through the browser's native messaging. It makes no
  > network requests, collects nothing and stores nothing.

- **Website:** https://syedmohdali121.github.io/SimpleMuteMac/
- **Support:** https://github.com/syedmohdali121/SimpleMuteMac/issues
- **Privacy policy:** https://syedmohdali121.github.io/SimpleMuteMac/privacy.html
- **Screenshots:** `docs/images/menu.png`, `docs/images/settings.png` (Partner Center asks
  for 640×400 or 1280×800; pad them onto a canvas of that size).
- **Store logo:** `browser-extension/icons/icon-128.png` (300×300 needed: render from
  `assets/icon.png`).

## Permission justifications

- **nativeMessaging:** to talk to the SimpleMuteMac app on the same Mac. That is the
  extension's whole purpose; it has no other channel.
- **alarms:** to try reconnecting to the app after the browser has put the extension's
  service worker to sleep, for when SimpleMuteMac starts after the browser.
- **Content script on https://meet.google.com/\***: to read and press Meet's microphone
  button. It runs on no other site.
