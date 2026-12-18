# Chrome Web Store listing (maintainer notes)

Text and details for the browser extension in the
[Chrome Web Store developer dashboard](https://chrome.google.com/webstore/devconsole).
Not linked from the site. The Edge Add-ons notes are in [edge-listing.md](edge-listing.md);
the two listings say the same things.

**Package:** `./ReleaseUtils/package-extension.sh` → `dist/SimpleMuteMac-extension-<version>.zip`,
the same zip as for Edge.

**Extension ID:** `neaeglbopppmapihgpgbmmjfhhekiake`, assigned when the draft was created
(2026-12-18, extension 1.3.1). It is `BridgeEndpoint.chromeWebStore` from 1.3.2: submit
for review only once an app release with it is out, so reviewers can test it.

**Publisher:** syedmohdali121@gmail.com, declared a non-trader (a free, open-source
personal project).

**Live:** <https://chromewebstore.google.com/detail/neaeglbopppmapihgpgbmmjfhhekiake>
since 2026-12-18 (1.3.1: Google Meet, Scaler, Bosscoder Academy), submitted the same day.
Settings › Install › Chrome Web Store opens it from app 1.4.0, and the README's Chrome and
Brave instructions point there. The live version, from Chrome's update check (`version` in
the `updatecheck`; the codebase ends in the version too):
`curl -sL "https://clients2.google.com/service/update2/crx?response=updatecheck&prodversion=131.0&acceptformat=crx3&x=id%3Dneaeglbopppmapihgpgbmmjfhhekiake%26uc"`.
An update is the same zip as Edge's, uploaded under Package; a new site permission means
a fresh in-depth review in both stores.

## Store listing tab

- **Summary:** taken from the manifest's description.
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
  > Supported sites: Google Meet, Scaler live classes and Bosscoder Academy sessions. Meet
  > is recognised in English only.
  >
  > It needs the SimpleMuteMac app (macOS 13 or later, version 1.3.2 or later), from
  > https://github.com/syedmohdali121/SimpleMuteMac. Without it, the extension does
  > nothing.
  >
  > Private by design: the extension runs only on the meeting sites it supports and talks only to
  > SimpleMuteMac on the same Mac, through the browser's native messaging. It makes no
  > network requests, collects nothing and stores nothing.

- **Category:** Productivity › Tools. **Language:** English.
- **Store icon:** `browser-extension/icons/icon-128.png`.
- **Screenshots:** `assets/edge-store/screenshot-*.png`, 1280×800 PNGs without alpha (the
  store refuses alpha), in their numbered order; the same files as for Edge.
- **Small promo tile:** `assets/chrome-store/promo-440x280.png`, 440×280, no alpha, from
  `./ReleaseUtils/make-store-images.sh`. No marquee tile.
- **Official URL:** none (needs a Search Console-verified domain).
- **Homepage URL:** https://syedmohdali121.github.io/SimpleMuteMac/
- **Support URL:** https://github.com/syedmohdali121/SimpleMuteMac/issues

## Privacy tab

- **Single purpose:**

  > Keeps the microphone mute of web meetings (Google Meet and the other supported sites)
  > in step with the SimpleMuteMac app on the same Mac: it presses the meeting's own
  > microphone button when the app mutes or unmutes, and tells the app when you mute or
  > unmute in the meeting.

- **nativeMessaging:** to talk to the SimpleMuteMac app on the same Mac. That is the
  extension's whole purpose; it has no other channel.
- **alarms:** to try reconnecting to the app after the browser has put the extension's
  service worker to sleep, for when SimpleMuteMac starts after the browser.
- **Host permissions** (content scripts on https://meet.google.com/\*,
  https://www.scaler.com/\* and https://video.bosscoderacademy.com/\*): to read and press
  the meeting's microphone button (on Scaler only on a live class page, on Bosscoder
  Academy only in a session's room). They run on no other site.
- **Remote code:** No. Every script is in the package.
- **Data usage:** tick none of the data types; tick all three certifications.
- **Privacy policy:** https://syedmohdali121.github.io/SimpleMuteMac/privacy.html

## Distribution tab

Free; Public; all regions.

## Test instructions tab

No username or password. Additional instructions (500 characters at most; paste as is):

```text
Needs the SimpleMuteMac Mac app 1.3.2+ (macOS 13+, Apple silicon): brew install --cask syedmohdali121/tap/simplemutemac
1. Open the app, install this extension, reload Meet tabs. The popup says Connected to SimpleMuteMac.
2. Start https://meet.google.com/new with Meet in English.
3. Press Control-Option-Command-M: Meet mutes; again unmutes.
4. Click Meet's mic or press Cmd-D: the menu bar icon follows.
Scaler and Bosscoder Academy need enrolled accounts; same code as Meet.
```
