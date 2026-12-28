<p align="center">
  <img src="assets/icon.png" width="128" alt="SimpleMuteMac icon">
</p>

<h1 align="center">SimpleMuteMac</h1>

<p align="center">
  One shortcut to mute your mic from anywhere on macOS.<br>
  <a href="https://github.com/syedmohdali121/SimpleMuteMac/releases/latest">Download</a>
</p>

<p align="center">
  <a href="https://github.com/syedmohdali121/SimpleMuteMac/actions/workflows/ci.yml"><img src="https://github.com/syedmohdali121/SimpleMuteMac/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/syedmohdali121/SimpleMuteMac/releases/latest"><img src="https://img.shields.io/github/v/release/syedmohdali121/SimpleMuteMac" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-black" alt="macOS 13+">
  <img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT">
</p>

Press <kbd>⌃</kbd><kbd>⌥</kbd><kbd>⌘</kbd><kbd>M</kbd> from any app and your mic goes quiet — no need to
find the right window first.

<p align="center">
  <img src="docs/images/menu.png" width="330" alt="The SimpleMuteMac menu while muted in a Zoom meeting: Muted, In a Zoom meeting · in sync, Unmute with its shortcut, Sound, Launch at Login, Settings">
  &nbsp;
  <img src="docs/images/settings.png" width="380" alt="SimpleMuteMac Settings, General pane: the mute shortcut, single key, Hold to Talk and Launch at Login">
</p>

SimpleMuteMac is a free, open-source menu bar app that gives macOS the global microphone mute
hotkey it never shipped with. It mutes the audio device itself, so a single shortcut
covers every app at once and keeps working while you are looking at something else.

> SimpleMuteMac is based on [MacMute](https://github.com/TuanBT/MacMute) by TuanBT,
> used under the MIT License. The original copyright notice is kept in [LICENSE](LICENSE).

## Why SimpleMuteMac?

SimpleMuteMac mutes your microphone at the **device level**, so it works with every app:
**Microsoft Teams, Zoom, Google Meet, Slack, Discord, FaceTime** — anything that captures
audio is covered.

Every meeting app has its own mute shortcut, and they share one limitation: **they only
listen while their own window is in front.** Teams, Zoom and Meet all stop hearing you the
moment you switch to your editor, your browser or your notes — which is exactly when you
need to mute. SimpleMuteMac sits below all of them and answers wherever you are.

For Microsoft Teams, Zoom and WhatsApp, SimpleMuteMac also presses the app's own Mute button so other
participants see you as muted, not just silent. The local API that third-party apps used
for this in Teams **no longer answers**: Teams 26198 still opened port 8124, 26213 does not.
The Accessibility API is the remaining way to keep that indicator in sync.

## Features

- **Global shortcut from anywhere** — configurable, default <kbd>⌃</kbd><kbd>⌥</kbd><kbd>⌘</kbd><kbd>M</kbd>
- **Single-key mute** — optional, off by default. Tap <kbd>Right ⌥</kbd> or <kbd>Right ⌘</kbd>
  on its own to mute or unmute, as well as the shortcut. Pressed with another key, a click,
  a drag or a scroll it stays an ordinary modifier, so ⌥-accents and ⌘-shortcuts are
  untouched; the toggle happens when the key comes back up. Holding it alone to talk is a
  separate tick under Hold to Talk, off by default. Not recommended where Right ⌥ types characters (AltGr
  layouts), with Sticky Keys, or if a remapper already uses the key. Needs Input
  Monitoring, asked for only when you choose a key; without it the shortcut keeps working
- **Hold to Talk** — optional, off by default. Tap the shortcut to toggle as always; hold
  it and the microphone only changes while the key is down — push-to-talk while muted,
  push-to-mute while live. Teams, Zoom and Meet each ship something similar, but only
  while their window has focus; this one does not care what you are looking at
- **Mutes every microphone** — not just the system default, because apps like Teams can pick
  a different input device. A microphone with neither a mute nor a level to turn down
  (some virtual devices) can't be silenced by any app; while muted, the icon turns amber
  when one in use does not confirm it is silent
- **Teams, Zoom and WhatsApp mute sync** — presses the real Mute button inside Teams, Zoom's
  **Meeting › Mute audio** and WhatsApp's **Call › Mute Microphone**, and presses a mute
  again if the app does not follow. With some USB
  microphones Teams matches the device's mute by itself, and then it is left to do so
  rather than pressed into flickering back. Each app can be switched off in
  **Settings › Meeting Apps** (requires Accessibility permission)
- **Web meetings sync, through a browser extension** — Google Meet and other web meeting
  sites, in Edge, Chrome or Brave: the extension presses the site's own microphone
  button and follows a mute made there (its button, or ⌘D in Meet). It talks only to
  SimpleMuteMac on this Mac, through the browser's native messaging: no network, no open
  port. From [Edge Add-ons][edge-addons] in Edge, or the [Chrome Web Store][chrome-web-store]
  in Chrome or Brave. See *Does it work with Google Meet?*
  and *Other web meetings*
- **Follows the meeting app, both ways** — the app is read for as long as the call has the
  microphone open: mute or unmute inside Teams, Zoom or WhatsApp — its button, its own shortcut, a
  headset it listens to — and the microphone follows, instead of the app showing you live
  over a microphone that is still muted. A meeting that joins muted mutes the microphone;
  one that joins live while you are muted is muted to match, rather than unmuting you.
  With more than one of them in a meeting, the one SimpleMuteMac noticed joining most
  recently is kept in step; the microphone mute still covers them all. Does nothing at all without Accessibility
- **A mute never outlives the call** — about five seconds after the last app stops using the
  microphone, and once macOS confirms nothing is, the mute is cleared, whoever set it. The
  next app to open the microphone starts from its own setting (Teams' "join muted", for
  example). If a microphone the call used is still silent afterwards — muted, or every input
  level at zero, before SimpleMuteMac touched it — the icon stays up, and a tap of the
  shortcut unmutes every device. That leftover only marks the icon muted while nothing is
  listening, or while every microphone in use is silent: another microphone can still be
  live
- **Works with all apps** — Meet, Slack, Discord, FaceTime, and more, as well as Teams, Zoom and WhatsApp
- **Audio feedback** — four sound styles (Click, Soft, Marimba, Chime) or off; falling tone
  for mute, rising for unmute. Hover over each option to preview the sound live
- **Hidden until it matters** — the menu bar icon appears only while an app has the
  microphone open: green while live, red while muted. With nothing listening it is gone,
  unless something is still muted, which it keeps on screen as a slashed monochrome mic
- **Safe** — restores all microphones on quit and on SIGTERM/SIGINT/SIGHUP. A force-quit or
  crash cannot run any code, so that restore happens on the next launch instead
- **Lightweight** — 0% CPU when idle: nothing is polled while no app has the microphone
  open, and during a call the only regular work is a glance at the Teams button, or Zoom's or
  WhatsApp's menu, twice a second. With a single key chosen, keyboard and mouse events are passed to the app as
  they happen, and only looked at while that key is down. About 4 ms from pressing the
  shortcut to silence; a single key acts when it comes back up
- **Launch at Login** — start automatically with macOS
- **Updates itself, when you say so** — checks GitHub once a day (switch it off in
  **Settings › About**), downloads a new release, and installs it when you click
  **Install and Relaunch** — never during a call. Only a release signed with SimpleMuteMac's
  update key is installed. See *How do updates work?*

## Install

**With [Homebrew](https://brew.sh):**

```bash
brew install --cask syedmohdali121/tap/simplemutemac
```

That installs it into Applications, ready to open: skip to step 3 below. Homebrew checks
the download against the SHA-256 in [the tap](https://github.com/syedmohdali121/homebrew-tap)
and clears the quarantine flag for you; the update-key signature is checked by the in-app
updater, not by Homebrew. Remove it with `brew uninstall --cask simplemutemac`, adding
`--zap` to remove its settings and logs too.

If macOS asks for your password because *git-credential-osxkeychain wants to use
"github.com" in your keychain*, click **Deny**: the install carries on. Homebrew asks that
of every tap outside its own, to check with GitHub whether the tap is private; it needs no
password for a public one.

**Or download it:**

1. Download the `.dmg` from the [latest release](https://github.com/syedmohdali121/SimpleMuteMac/releases/latest)
   and drag **SimpleMuteMac** into Applications.

2. **Clear the quarantine flag.** SimpleMuteMac is signed with its own certificate rather than with a paid Apple
   Developer ID, so macOS blocks it until you do. Run this once in Terminal:

   ```bash
   xattr -cr /Applications/SimpleMuteMac.app
   ```

   Alternatively: open SimpleMuteMac, let it be blocked, then go to
   **System Settings › Privacy & Security** and click **Open Anyway**.

3. On first launch, the welcome offers **Meeting app sync**. Allow it and macOS asks for
   **Accessibility** permission, so SimpleMuteMac can press and read the Mute button inside
   Teams, Zoom and WhatsApp. Skip it and muting still works — you only lose the visible mute indicator
   in those apps, and SimpleMuteMac following what you do there. Allow it later from
   **Settings › Permissions**.

   From 1.0.2 on, updates keep these permissions. Updating to 1.0.2 from an earlier
   version asks once more: the updated app opens **Settings › Permissions** when it
   notices. Remove the old SimpleMuteMac entry with **–** and allow it again. The same goes
   for **Input Monitoring** if you use a single key. macOS does not always show its own
   prompt for Input Monitoring; if SimpleMuteMac is not in that list, add it with **+**
   and choose **Quit & Reopen**.

## Menu bar icon

The icon appears while an app is using your microphone (recording from it, not just
playing through a headset), while you are muted, or to show a warning or an update, and
shows the microphone's real state:

<p align="center">
  <img src="docs/images/icon-states.png" width="600" alt="The menu bar icon's four states: a green mic while an app is listening, a red crossed mic when muted, an amber crossed mic when a microphone in use can't confirm it is silent, and a monochrome crossed mic when muted with nothing listening">
</p>

| Icon | Meaning |
|---|---|
| *(no icon)* | Nothing is listening, you are not muted, and there is no warning or update to show |
| Green mic | An app has your microphone open |
| Red crossed mic | Muted, and every microphone in use confirms it is silent |
| Amber crossed mic | Muted, but a microphone in use does not confirm it: it ignores the mute (some virtual devices do), or its mute cannot be read. The menu names it: "Muted, 1 input not confirmed: …" |
| Yellow dot on the icon | The shortcut or the single key stopped working (another app took the shortcut, Input Monitoring was turned off, or macOS stopped watching the key). Shown even with nothing listening, until you open the menu; the menu says what is wrong, with **Fix in Settings…** |
| Monochrome crossed mic | Muted with nothing listening. With the app muted, the next app to open any mic hears silence; with only a leftover, that microphone is silent but another one can be live |

To reach **Settings** while the icon is hidden, open SimpleMuteMac again from Spotlight,
Launchpad or Finder. Launching it by hand opens Settings too; launching at login does not.
The first time you open it by hand, a short **welcome** comes up instead: the shortcut,
an optional single key, Launch at Login, and meeting app sync. Show it again from
**Settings › General › Welcome › Show Again**.

<p align="center">
  <img src="docs/images/welcome.png" width="380" alt="The welcome window: the mute shortcut, an optional single key, Launch at Login, and meeting app sync with Accessibility allowed">
</p>

Click the icon. The menu holds the mute itself and the two things worth changing between
calls; everything set once and then left alone lives in **Settings…**

| Menu | Description |
|---|---|
| **Mute / Unmute** | The same toggle as the shortcut, for when the menu is already open |
| **Sound** | Click, Soft, Marimba, Chime, or Off — hover to preview |
| **Launch at Login** | Start with macOS |
| *Meeting sync line* | Which meeting app you are in a meeting in, or which are synced, or that Accessibility is needed |
| *⚠︎ lines* and **Fix in Settings…** | Only while the shortcut or the single key does not work: what is wrong, and the Settings pane that fixes it |
| **Grant Accessibility Access…** | Only while meeting app sync is not allowed; opens **Settings › Permissions** |
| **Settings…** | The window below |
| **About SimpleMuteMac** | Opens **Settings › About** |

**Settings** is a window with a sidebar, like System Settings, with the app's icon and version at the top. It opens where you left
it, unless something needs fixing: then it opens on that pane, which is marked with an
orange dot. **Quit SimpleMuteMac** sits at the bottom of the sidebar, the way out while
the menu bar icon is hidden. ⓘ buttons explain the less obvious settings.

| Pane | What is there |
|---|---|
| **General** | **Mute shortcut**: click **Change…**, then press any key combination, with a live modifier preview; Esc cancels; **Reset** goes back to ⌃⌥⌘M, or tries it again if it could not be registered. ⌘W and ⌘Q cannot be bound. A red line says so if the shortcut could not be registered. **Single key**: None, Right Option or Right Command, tapped alone to mute or unmute; a row appears if it needs Input Monitoring. **Hold to Talk**: tap to toggle; hold to change the mic only while the key is down, for the shortcut and, separately, the single key. The single key is off by default: a modifier held while deciding on a shortcut would otherwise open a muted mic after 0.4 s. Also **Launch at Login**, and **Welcome › Show Again** |
| **Meeting Apps** | A switch each for **Teams**, **Zoom** and **WhatsApp**, all on, with whether each is running or in a meeting. Under **Browser**, a **Web meetings** switch (on) for Google Meet and the other supported sites, and the **Browser extension**: which browsers it is connected in and which copy each runs (Edge Add-ons, Chrome Web Store, or from a folder), with a note if a browser has more than one, and an **Install** menu: **Edge Add-ons** opens the store page in Edge, **Chrome Web Store** in Chrome or Brave, **From a Folder…** prepares the copy for the browser's Load unpacked (Edge, Chrome, Brave or Chromium) |
| **Sound** | The feedback sound (Off, Click, Soft, Marimba, Chime); **Play** previews it |
| **Permissions** | Whether Input Monitoring and Accessibility are allowed. **Open…** takes you to Input Monitoring in System Settings; **Allow…** asks for Accessibility, or opens its System Settings page if macOS has asked once already |
| **Troubleshooting** | **Force Unmute All** clears the mute on every input device, whatever put it there, sets any input level left at zero back to full, and asks Teams to unmute — the escape hatch for a microphone that is silent with nothing in macOS to explain it. **Report a problem**: choose a span (last hour, today, the last 3 days or everything kept) and click **Save Zip**, then **Show Zip** and **Open Issue…** to attach it to a new GitHub issue. **Verbose logging** lists every device after each change, for reproducing a problem, and switches itself off after a day. **Log files › Show in Finder** reveals the logs: one file per launch, each kept for a week after it was last written, 20 MB at most together |
| **About** | Version, **Check Now** for updates, with **Install and Relaunch** and the release notes once one is downloaded, and **Automatically check for updates** (on). Links to the source code, changelog and license |

<p align="center">
  <img src="docs/images/meeting-apps.png" width="380" alt="Settings › Meeting Apps: switches for Teams, Zoom and WhatsApp, and under Browser, Web meetings and the browser extension, connected to Microsoft Edge (from a folder), with its Install menu">
</p>

## FAQ

### How do I mute my microphone on macOS with a keyboard shortcut?

macOS has no built-in global mute hotkey — the mute key on a Mac keyboard silences output,
not your microphone. SimpleMuteMac adds the missing one: press <kbd>⌃</kbd><kbd>⌥</kbd><kbd>⌘</kbd><kbd>M</kbd>
from any app, or bind whatever combination you prefer.

### Does it mute every app, or only the one in front?

Every app. SimpleMuteMac writes to the audio device through CoreAudio rather than asking any
particular program to be quiet, so Zoom, Google Meet, Slack, Discord, FaceTime, OBS and
anything else recording at that moment all go silent together. It mutes every input
device, not just the current default, because apps sometimes pick a different one.

### Microsoft Teams already has a push-to-talk shortcut. Why use this?

Teams does have one — hold <kbd>⌥</kbd><kbd>Space</kbd> once you enable *Keyboard shortcut
to unmute* in Settings › Privacy. So do Zoom and Google Meet. All three share a limit:
they only respond while their own window is in front. The moment you are reading a
document, checking code or taking notes, the shortcut is not listening. SimpleMuteMac's works
from wherever you actually are, and mutes the device rather than the app.

### My Teams mute tool stopped working — can SimpleMuteMac replace it?

If it talked to Teams over the local API on port 8124, that route is gone: Teams 26198
still opened the port, 26213 does not. SimpleMuteMac never depended on it. Muting happens in the
audio device, which no vendor can retire, and the Teams button is pressed through the
Accessibility API instead.

### How is this different from other mute utilities?

Three things, and each is checkable rather than a matter of taste: it mutes at the device
level so no app can talk over it, it presses the Teams Mute button so people see you muted
instead of merely hearing nothing, and it is MIT-licensed with no account and no telemetry.
Its only network traffic is checking GitHub for updates (daily, which you can switch off,
or when you click **Check Now**) and downloading one you install.

### Is it free?

Yes — free, open source, MIT licensed. No account, no subscription, no analytics. See the
[privacy notes](https://syedmohdali121.github.io/SimpleMuteMac/privacy.html).

### How do updates work?

Once a day (and a minute after launch, if a day has passed) SimpleMuteMac downloads the
latest release's signed `update.json` from GitHub. That is an ordinary download carrying
the app's version; nothing else is sent. From 1.3.1 it is not a request to GitHub's API,
so the API's hourly limit per network (which a shared hotspot or office network can use
up) no longer gets in the way. Switch it off under **Settings › About › Automatically check for updates**;
**Check Now** still works.

A newer release is downloaded in the background, and a blue dot on the menu bar icon says
it is ready until you open the menu. It is installed only when you click **Install and
Relaunch**, in the menu or in Settings › About, and never while a microphone is in use or
a mute is on: installing quits SimpleMuteMac for a moment, which would hand the call your
microphone back, or lift the mute.

After an update with something worth showing, **What's New** opens once with the main
changes in short. Open it again under **Settings › About › What's new**; **See All
Changes…** there opens the [changelog](CHANGELOG.md).

Before installing, SimpleMuteMac checks that the release's update description is signed
with its own update key, that the download matches it byte for byte, and that what it
unpacks is exactly the SimpleMuteMac that was signed for (its version and its code
directory hash), with its code signature intact, and runs on this Mac. That is checked
again just before the app is replaced, where it is. The version you had is kept until the
new one has started; if it fails to, the old one is put back and opened. If SimpleMuteMac
cannot write to the folder it is in, it says so and links to the release instead. The
update key never leaves the maintainer's Mac: GitHub, or anyone with access to the
repository, cannot sign an update.

Installed with Homebrew? It updates itself the same way, and that is the better way: it
refuses while a microphone is in use or a mute is on. `brew upgrade` can update it too
when it is behind the latest release, but it quits SimpleMuteMac to do so, and quitting
gives your microphone back. Run `brew upgrade` with no call going on.

### What permissions does it need?

Muting needs none at all. **Accessibility** is only used to press and read the Mute
button inside Teams; deny it and muting still works, but Teams' own Mute button no longer
follows SimpleMuteMac, and mutes made inside Teams are no longer followed either. **Input Monitoring** is only asked for when you choose a single key: telling a
tap of Right ⌥ from ⌥ used with another key means watching key presses. They are only
checked for whether another key went down, never stored or logged, and nothing is
blocked or changed. Deny it and the shortcut still works.
SimpleMuteMac never asks for microphone access, because it silences the device rather than
listening to it. The browser extension asks only for **native messaging**, to reach the
app, and **alarms**, to try again when the app starts later. It runs only on the web
meeting sites it supports (listed in the [privacy policy](https://syedmohdali121.github.io/SimpleMuteMac/privacy.html)),
and there only looks for the meeting's microphone and leave buttons.

### Does it work with AirPods, USB microphones and Bluetooth headsets?

Yes. Every input device with a mute or an input level that can be set is muted, and
SimpleMuteMac keeps up as devices are plugged in and removed. Devices that accept a mute
and quietly ignore it — some virtual ones do — are detected and silenced by dropping
their input level instead. A device with neither control, which some virtual microphones
are, cannot be silenced by any app; the log lists it.

### macOS says SimpleMuteMac is damaged or from an unidentified developer

It is not signed with a paid Apple Developer ID. Run `xattr -cr /Applications/SimpleMuteMac.app`
once, or open it and click **Open Anyway** in System Settings › Privacy & Security. See
[Install](#install).

### Can I put Hold to Talk on a mouse button?

Not through your mouse software. A button remapped to a keyboard shortcut in Logitech
Options+ — and in every remapper that works this way — sends the whole combination as one
instant press-and-release, measured at 3 ms here, however long you actually hold the
button down. The length of your press never leaves the mouse driver, so SimpleMuteMac receives
a tap and toggles. Such a button is fine for toggling; it cannot do push-to-talk.

### Does Hold to Talk work with Microsoft Teams?

Yes, and it presses the Teams Mute button on both edges, which it has to. That button is
a second, app-level mute: opening the microphone without pressing it would leave you
talking while Teams still shows you — and treats you — as muted.

### What happens if macOS never reports that I let go?

It can happen: the hotkey release event goes missing if the modifiers come up before the
key. SimpleMuteMac also watches the modifier keys themselves, gives up on any hold after 30
seconds, and ends one on sleep, on a locked screen, and on a switched session. A hold that
goes missing always ends with the microphone back where it started, never left open.

### What happens if I mute or unmute inside Teams itself?

SimpleMuteMac follows. While a call has the microphone open it reads the Teams Mute button
twice a second, so clicking it, using Teams' own shortcut or pressing a headset button
that Teams listens to moves SimpleMuteMac's mute too, with the same tone the shortcut plays.
When the call ends the mute is cleared, so the next call starts from Teams' own setting. The other direction works
as before: the shortcut presses the Teams button, and a mute is pressed again if Teams does
not follow. Behind another app — a full-screen remote desktop, say — Teams can show a press
over a second late, so there it gets two seconds before it is pressed again; any sooner, and the
second press undid the first, sending a mute straight back to live. If Teams still
refuses, you hear the error tone.
An unmute is pressed only once. If Teams still shows muted after it, you may have muted
yourself there meanwhile, so SimpleMuteMac mutes the microphone too, with the mute tone,
rather than put you back live. If you did mean to unmute, press the shortcut again. While an
organiser keeps you muted, the microphone stays muted as well. (Holding a key to talk is
pressed again: letting go mutes.) Teams itself often still goes live again if you mute there
within about a second of unmuting with the shortcut
([#54](https://github.com/syedmohdali121/SimpleMuteMac/issues/54)).
Some USB microphones need no press at all: Teams matches its mute to the device's on its
own, and a press on top of that toggles it straight back. Once SimpleMuteMac sees that in a
call, it gives Teams half a second to follow by itself and only presses if it did not.

### Does it work with Zoom?

Yes, from 0.4.0. In a Zoom meeting SimpleMuteMac presses **Meeting › Mute audio** /
**Unmute audio** in Zoom's menu bar — without opening the menu or bringing Zoom forward —
and reads that item twice a second, so muting inside Zoom mutes the microphone too. Zoom
shows a change about a second after it, so it is given a second and a half before a mute is
pressed again (an unmute is pressed only once, as in Teams). Zoom does not mute the device itself, unlike Teams, so a mute made in Zoom
is only seen through that menu; with Accessibility off, Zoom's own button and the
microphone are independent. Host controls such as *Mute all* are never touched.

This is the Zoom desktop app with its menus in English. Zoom in a web browser, or with its
menus in another language, is not detected: muting the microphone works as everywhere
else, but Zoom's own button is not kept in step.

### Does it work with WhatsApp?

Yes, from 0.5.0, in 1:1 voice and video calls. During a call SimpleMuteMac presses
**Call › Mute Microphone** in WhatsApp's menu bar — without opening the menu or bringing
WhatsApp forward, and whether the call is in its full window or the small floating one —
and reads that item's checkmark twice a second, so muting inside WhatsApp (its button or
⌃⌘M) mutes the microphone too. In testing with WhatsApp 26.48 the checkmark followed a
change within a second, so a press is checked a second and a half later, and a mute is
pressed again if WhatsApp did not follow (an unmute is pressed only once, as in Teams). WhatsApp neither mutes the device itself nor reacts to
the device being muted, so with Accessibility off its own button and the microphone are
independent, and a mute made by something else during a live WhatsApp call (a headset
button, another app) is kept rather than undone. Chat › *Mute*, which silences a chat's
notifications, is never touched. A call that is still ringing is not a call yet.

This is the WhatsApp desktop app with its menus in English, in 1:1 and group calls, voice
and video. WhatsApp Web in a browser is not detected: muting the microphone works as
everywhere else, but WhatsApp's own button is not kept in step.

### Does it work with Google Meet?

Yes, from 0.6.0, with the SimpleMuteMac browser extension in a Chromium browser (tested
in Microsoft Edge; Chrome and Brave use the same code). In a meeting, SimpleMuteMac
tells the extension to mute or unmute, and it presses Meet's microphone button only if
Meet shows otherwise, then checks Meet followed. A mute or unmute made in Meet — its
button or ⌘D — mutes or unmutes the microphone too. The pre-join screen is not a meeting.
Meet does not react to the device being muted, so a mute made by something else during a
live Meet call is kept rather than undone.

**Adding the extension in Edge:** install it from [Edge Add-ons][edge-addons] (from
SimpleMuteMac 1.2.0 also through Settings › Meeting Apps › Browser extension › **Install** ›
**Edge Add-ons**), then reload any meeting tab that was already open: a browser only adds
an extension to pages opened after it. The store updates it; reload open meeting tabs after
an update too. An update that adds a site asks for its permission, and Edge may turn the
extension off until you allow it: open `edge://extensions`, accept the new permission and
turn the extension back on. It needs SimpleMuteMac 1.0.1 or later, the first to accept the
store's copy, and 1.1.0 or later for sites like Scaler that release the microphone while
muted.

**In Chrome or Brave:** install it from the [Chrome Web Store][chrome-web-store] (from
SimpleMuteMac 1.4.0 also through Settings › Meeting Apps › Browser extension › **Install** ›
**Chrome Web Store**), then reload any meeting tab that was already open. The store updates
it, as above. It needs SimpleMuteMac 1.3.2 or later, the first to accept this store's copy.

**From a folder** (in any of these browsers, if you prefer): Settings › Meeting Apps ›
Browser extension › **Install** › **From a Folder…** shows its folder and copies its
path. In the browser, open the Extensions page (Edge: `edge://extensions`, Chrome:
`chrome://extensions`), turn on **Developer mode**, choose **Load unpacked**, and pick that
folder (⌘⇧G, then paste the path). Reload any meeting tab that was already open. Once is
enough: SimpleMuteMac keeps the folder up to date, and Settings says when to reload the
extension to pick up an update.

Install one copy per browser profile: with more than one in a profile, each tries to keep
Meet in step. Moving from the unpacked copy to a store's? Remove the unpacked one from that
profile first (Extensions › Remove) and reload any open meeting tab.

**With the Meet tab in the background** (another tab in front of it in its window), Meet
still takes the press but does not show it until you look at the tab again. SimpleMuteMac
then goes by what it last saw plus its own presses, and checks again as soon as the tab is
in front. With the browser behind another app, nothing changes: Meet shows the press at
once. Meet's labels are matched in English: with Meet in another language no meeting is
recognised, so Meet's own button is left alone, and muting the microphone works as
everywhere else.

**What can reach it:** only the SimpleMuteMac extension. The browser starts the bundled
relay for that extension alone, the relay talks only to the SimpleMuteMac in its own app
bundle, and the app only accepts that relay, run by you. Websites and other extensions
cannot reach the app. They can, however, press buttons on the Meet page like any script
there, and so can another extension allowed onto `meet.google.com`. So an unmute seen in
Meet is only taken as yours right after you click Meet's own microphone button or press
⌘D, which no script can fake. Anything else that turns Meet live, Meet's "You're muted"
pop-up included, is answered by muting Meet back to match a muted microphone: unmute with
the microphone button, ⌘D or SimpleMuteMac's shortcut instead. A mute seen in Meet is
always followed: muting cannot expose you. One limit remains: a script on the Meet page
that sets out to do so can disguise the page so that a click you meant for something
else lands on Meet's microphone button, and that unmute is followed. Only allow
extensions you trust onto `meet.google.com`. A program already running as you could start the relay itself, but it could just as
well mute or unmute the microphone directly, so the bridge adds no way in.

### Other web meetings

From 1.1.0 the extension keeps a list of sites, Google Meet first, and handles each the same
way: the shortcut mutes or unmutes the site's own microphone button, a click on that button
mutes or unmutes the microphone, and an unmute is only taken as yours right after you click
it. Settings › Meeting Apps › **Web meetings** switches them all on or off, and the menu
names the site you are in.

Some sites stop using the microphone while you are muted, so to macOS a muted meeting looks
like no call at all. While a tab on such a site is in its meeting, SimpleMuteMac keeps the
call going anyway: the icon stays (muted), the mute is kept, and the shortcut still unmutes
the site. Joining muted starts the call too. Leaving the meeting ends it, and the mute is
cleared a few seconds later, as after any call.

The sites today: **Google Meet**; **Scaler** live classes; and **Bosscoder Academy**
sessions, where ⌘D works as in Meet (from extension 1.3.0, in both stores; tested
in a mentor session in Edge, the student view not yet).

Want a site added? [Ask for
one](https://github.com/syedmohdali121/SimpleMuteMac/issues/new?template=feature_request.yml).

### What if I am in calls in two of these apps at once?

The shortcut still mutes the microphone for all of them. Only the app SimpleMuteMac
noticed joining most recently has its own Mute button kept in step; the others keep their
own setting, so they may show live over a muted microphone. When that meeting ends, the
app noticed next most recently is kept in step again. An app not in a meeting is looked
for again at most every 1.5 s for the first 10 s of the microphone being in use, every 5 s
until a minute, then every 15 s, so a call joined during a long one can take 15 s or more
to be noticed; with two calls already running when SimpleMuteMac starts, the order it
finds them in decides. Teams and Zoom both react
to the microphone's mute themselves, and keeping both in step at once made them fight
over it; doing that properly is planned.

### What if something unmutes my microphone behind SimpleMuteMac's back?

A driver resetting, a headset switching Bluetooth profile or another app can clear a
device's mute — and so does Teams, which writes its own mute into the device, so
unmuting inside Teams clears SimpleMuteMac's. SimpleMuteMac mutes the device again at once, then asks
Teams. If Teams shows you live, and was showing you muted, that was you unmuting in Teams,
and the microphone follows. If Teams shows you muted, the mute stays. If SimpleMuteMac
cannot see Teams at all, or Teams shows live without ever having shown the mute, the mute
stays and you hear the mute tone, so you know you are still not being heard.
If the mute keeps coming off, it holds the device at zero volume instead. If neither
works, it plays the error tone and shows a warning, so the icon never claims a mute
that is gone.

### I was heard while muted — how do I report it?

<p align="center">
  <img src="docs/images/troubleshooting.png" width="380" alt="Settings › Troubleshooting: Force Unmute All, Report a problem with a span and Save Zip, Verbose logging, and the log folder">
</p>

Open **Settings › Troubleshooting**, choose a span under **Report a problem** that covers when
it happened, and click **Save Zip**. SimpleMuteMac saves `SimpleMuteMac-diagnostics-….zip` in
`~/Library/Logs/SimpleMuteMac/Reports`. **Show Zip** shows it in Finder; **Open Issue…** opens a
new [GitHub issue](https://github.com/syedmohdali121/SimpleMuteMac/issues/new) to drag it into,
with when it happened. If it happens again, turn on **Verbose logging** first for more detail.

The zip holds the log for that span, the launch details from before it, and a summary of your
settings, permissions and devices: device names, mute states, timestamps, never audio or
anything you type. Your home folder, your name and Bluetooth addresses are taken out where
they can be found, which is not a guarantee: look it over before posting it publicly.
The logs themselves are in `~/Library/Logs/SimpleMuteMac`, one file per launch: files not
written to for a week are deleted, and the oldest sooner once they pass 20 MB together. The
last five report zips are kept in its Reports folder.

## Known limitations

What SimpleMuteMac does not do yet, or cannot do on macOS. Apart from microphones that can't
be silenced at all (below), muting works in every case here; these are about the extras
around it. Known bugs and planned work are
[open issues](https://github.com/syedmohdali121/SimpleMuteMac/issues).

- **Not signed with an Apple Developer ID.** SimpleMuteMac has its own certificate rather
  than Apple's notarization, so macOS asks you to clear the quarantine flag once (see
  [Install](#install)).
- **Apple silicon only** for the downloads. On an Intel Mac, build from source; the in-app
  updater does not update such a build.
- **One meeting app kept in step at a time.** In calls in two apps at once, the one that
  joined most recently has its Mute button kept in step; the microphone mute still covers
  both. See *What if I am in calls in two of these apps at once?* and
  [#26](https://github.com/syedmohdali121/SimpleMuteMac/issues/26).
- **A mute inside Teams within about a second of unmuting with the shortcut can be undone by
  Teams itself.** Look at the menu bar icon, and mute again if it shows you live
  ([#54](https://github.com/syedmohdali121/SimpleMuteMac/issues/54)).
- **Meeting sync reads English labels** in Zoom, WhatsApp and Google Meet. With another
  language those apps may not be kept in step.
- **Only the web meeting sites the extension lists are kept in step** (Google Meet, and the
  others in its site list), and only in Chromium browsers (Edge, Chrome, Brave). Other
  sites, Safari and Firefox are still covered by the microphone mute.
- **A Meet tab in the background** takes a mute, but Meet shows it only once the tab is in
  front again.
- **Some microphones cannot be silenced**, or cannot be confirmed silent, such as virtual
  devices with neither a mute nor a level. While muted, the icon turns amber when a
  microphone in use does not confirm it is silent.
- **Diagnostics are not anonymised.** Report a problem takes out your home folder, your
  name and Bluetooth addresses where it can find them, but look the zip over before you
  post it.

## Requirements

- macOS 13 or later
- **Accessibility** permission — for Teams, Zoom and WhatsApp mute button sync (muting itself needs no permission)
- For web meetings: the SimpleMuteMac extension, from [Edge Add-ons][edge-addons] in Edge
  or the [Chrome Web Store][chrome-web-store] in Chrome or Brave (or with Load unpacked)

## How it works

```mermaid
flowchart LR
    keys["Shortcut / single key<br/>menu / Settings"] --> app
    subgraph app["SimpleMuteMac (menu bar app)"]
        engine["Mute engine<br/>(SimpleMuteCore)"]
        audio["Audio controller<br/>CoreAudio devices"]
        sync["Sync engine"]
        ui["Menu bar icon<br/>Settings"]
        updater["Updater"]
        engine --> audio
        engine --> sync
        engine --> ui
    end
    audio --> mics["Every input device<br/>(mute, or level to zero)"]
    sync -->|Accessibility| desktop["Teams, Zoom, WhatsApp<br/>(their own Mute button)"]
    sync -->|"local socket"| host["SimpleMuteBridge<br/>(native messaging host)"]
    host --> ext["Browser extension"] --> meet["Web meeting tab"]
    updater -->|"signed release"| gh["GitHub Releases"]
```

- **Muting** happens on the devices themselves, through CoreAudio: every input device, so
  whatever app is recording is silenced. The decisions (what to mute, what to put back,
  what a device that ignores its mute needs) live in `SimpleMuteCore`, which has no
  CoreAudio in it and is unit-tested against devices that misbehave.
- **Meeting sync** keeps the meeting app's own Mute button in step, both ways: through
  Accessibility for the desktop apps, and through a browser extension for web meetings
  (one entry per site in `browser-extension/lib/sites.js`). The
  extension talks only to SimpleMuteMac on this Mac, through the browser's native messaging
  and a socket only your account can open.
- **Updates** come from GitHub Releases, and a release is installed only if it is signed with
  SimpleMuteMac's update key.

Source layout: `Sources/SimpleMuteCore` (logic), `Sources/SimpleMuteMac` (the app),
`Sources/SimpleMuteBridge` (the native messaging host), `browser-extension/`, and
`Tests/` (unit tests, and the end-to-end harness). [CONTRIBUTING.md](CONTRIBUTING.md) has
more.

## Build from source

```bash
git clone https://github.com/syedmohdali121/SimpleMuteMac.git
cd SimpleMuteMac
swift test
node --test browser-extension/tests/*.test.js   # the extension's logic
./build.sh       # builds dist/SimpleMuteMac.app
```

### End-to-end tests

`./e2e.sh` runs SimpleMuteMac for real on your Mac and checks it from the outside: the
device's own mute, the audio that actually arrives (exactly zero while muted), and the
app's state through a test hook that only exists in a `./build.sh --e2e` build. It covers
the shortcut and single key as real key presses, an outside unmute, switching inputs
mid-call, quitting and crashing while muted, idle CPU, the amber and badge states, an
update served from this Mac (refused when tampered with, never mid-call, rolled back on
failure, relaunched as the new version), Google
Meet and a site that stops recording while muted (Playwright's Chromium against stand-in pages), and solo Zoom and Teams meetings when
those apps are installed and signed in. See [Tests/E2E/README.md](Tests/E2E/README.md).
It needs a microphone, so CI does not run it.

Each ad-hoc build is a new app to macOS, so Accessibility and Input Monitoring have to
be granted again after every rebuild. To avoid that while developing, create a local
self-signed signing identity once; `build.sh` uses it when present, and it never leaves
your Mac. Releases are signed with a separate release certificate that only the
maintainer's Mac holds (`ReleaseUtils/build_release.sh` refuses anything else):

```bash
./ReleaseUtils/make-local-signing-identity.sh
```

## Versioning

SimpleMuteMac follows [Semantic Versioning](https://semver.org): a release that changes how
you use it in a way that breaks what you had raises the major version (1.x → 2.0.0), one
with new features the minor version (1.0.0 → 1.1.0), and one with only fixes the patch
version (1.0.0 → 1.0.1). What changed in each version is in [CHANGELOG.md](CHANGELOG.md).

Merged changes wait on `main` and are released together, so this page can describe something
that is not in the latest release yet: see **Unreleased** in the changelog.

Releasing: push a `vX.Y.Z` tag on `main`. `release.yml` checks it and leaves a draft
release with its notes; nothing is built in CI. Then, on the Mac that holds the update key,
`./ReleaseUtils/publish-update.sh vX.Y.Z` builds the `.dmg`, `.zip` and `.pkg` from a clean
checkout of that tag (it must be on `main`), signs the zip for the updater (the keychain asks
first), replaces the draft's files with these, publishes the release, and points the
[Homebrew cask](https://github.com/syedmohdali121/homebrew-tap) at the new dmg.

## Contributing and security

Bug reports and pull requests are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md). To
report a security problem, please don't open an issue; see [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE)

[edge-addons]: https://microsoftedge.microsoft.com/addons/detail/dpmnjppcjnhkegcndjiokmhlefbkadel
[chrome-web-store]: https://chromewebstore.google.com/detail/neaeglbopppmapihgpgbmmjfhhekiake
