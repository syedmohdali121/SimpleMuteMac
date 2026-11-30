# End-to-end tests

`./e2e.sh` checks SimpleMuteMac the way you would, on this Mac. It builds a test copy of the
app, quits any running SimpleMuteMac, runs the scenarios, then starts your normal copy again.

```bash
./e2e.sh                 # everything, about 4 minutes
./e2e.sh --quick toggle  # chosen scenarios; --quick shortens the idle CPU check
./e2e.sh --list          # what there is
```

Results print as they go and are saved to `dist/e2e/report.txt`, with the app's log for any
scenario that fails.

## What it checks, and how

- **From outside the app.** The runner (`Tests/E2E/Runner`, the `SimpleMuteE2E` tool) records
  from the microphone as a meeting app would. Muted means three things agree: the device's
  own mute, the app's state, and the audio that arrives, which must be exactly zero once
  what was already captured is through (it reports how long that took, usually under 100 ms).
- **Real keys.** The shortcut and the single key are posted as real key events.
- **A test hook** reports the app's state and stands in for things that cannot be caused on
  demand (a broken shortcut, sleep and wake). It is compiled only into `./build.sh --e2e`
  (`dist/e2e/`), listens only when launched with `SIMPLEMUTE_E2E=1`, on a socket only you can
  open. The app you install has none of it.
- **Google Meet** (`Tests/E2E/meet`): Playwright's own Chromium, headless, with the extension
  loaded and a stand-in Meet page served at `meet.google.com` (`fixture/meet.html`, built
  from what was measured on the real Meet). The real Meet stays on the manual checklist.
- **Zoom and Teams** start a solo meeting through Accessibility, camera off, then end it,
  and quit the app if the test started it. They are skipped, not failed, when the app is
  not installed or not signed in.

## Setting up

Once, for the terminal you run it from:

- **Microphone** and **Accessibility** in System Settings › Privacy & Security.
- For Meet: `cd Tests/E2E/meet && npm install && npx playwright install chromium`.

Playwright and its browser are for these tests only; nothing here ships with the app.

## Still checked by hand

Before a release: a real call in Teams, Zoom and WhatsApp; AirPods connected mid-call; a
real sleep and wake while muted; the real Google Meet; how the icons look.
