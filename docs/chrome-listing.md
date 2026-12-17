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

**Store page, once approved:** <https://chromewebstore.google.com/detail/neaeglbopppmapihgpgbmmjfhhekiake>.
Then add Install › Chrome Web Store to Settings and point the README's Chrome and Brave
instructions at it.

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
  > Supported sites: Google Meet, Scaler live classes and Bosscoder Academy sessions.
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
- **Screenshots:** `assets/edge-store/screenshot-*.png`, 1280×800, in their numbered order.
- **Promo tiles:** optional; none.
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

No username or password. Additional instructions (paste as is):

```text
This extension is the companion to SimpleMuteMac, a free, open-source macOS menu bar app (macOS 13 or later, Apple silicon, version 1.3.2 or later): https://github.com/syedmohdali121/SimpleMuteMac (or: brew install --cask syedmohdali121/tap/simplemutemac). It talks only to the app, through native messaging. It makes no network requests and collects and stores nothing. On Windows, ChromeOS or Linux, or on a Mac without the app, the popup says SimpleMuteMac is not running or not set up and the extension does nothing. That is expected.

To test with Google Meet (no test account needed, any Google account works):
1. Install and open SimpleMuteMac. In its Settings > Meeting Apps, Web meetings is on by default.
2. Install this extension in Chrome and reload any open Meet tab. The popup shows "Connected to SimpleMuteMac".
3. Start a meeting at https://meet.google.com/new.
4. Press Control-Option-Command-M from any app: Meet's microphone button turns muted. Press it again to unmute.
5. Click Meet's microphone button (or press Cmd-D in Meet): the app's menu bar icon follows.

Scaler and Bosscoder Academy: live classes and mentor sessions need an enrolled account, which we cannot provide. Both go through the same code as Meet and are covered by the unit and end-to-end tests in the repository (browser-extension/tests, Tests/E2E/meet).
```
