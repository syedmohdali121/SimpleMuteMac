# End-to-end tests

`./e2e.sh` checks SimpleMuteMac the way you would, on this Mac. It builds a test copy of the
app, quits any running SimpleMuteMac, runs the scenarios, then opens the copy that was running again.

```bash
./e2e.sh --changed       # only what your changes since main can affect
./e2e.sh --failed        # only what failed, or was not reached, when last run
./e2e.sh                 # everything
./e2e.sh --quick toggle  # chosen scenarios; --quick shortens the idle CPU check
./e2e.sh --real          # the real Teams and Zoom, not the stand-ins
./e2e.sh --list          # what there is
./e2e.sh --force         # run even while a microphone is in use (see below)
```

**Which to run.** Before a pull request, `./e2e.sh --changed`. Before a release, everything
with the real apps: `./e2e.sh --real`. Also `./e2e.sh --real zoom` (or `teams`) after changing
how that app's control is found.
`--changed` compares with `origin/main`, uncommitted and new files included, and says which
scenarios each file asks for. The rules are in `Runner/Affected.swift`. A file no rule knows,
and shared code such as `AppDelegate.swift`, runs everything, so add a rule only for a file
whose reach is certain.

It will not start while any microphone is in use: it quits SimpleMuteMac first, and quitting
unmutes, so a call going on would be opened. End the call, or pass `--force`.

Results print as they go and are saved to `dist/e2e/report.txt`, with the app's log for any
scenario that fails. A scenario that leaves a microphone recording that was not when it began
fails ("left … in use") and the run stops there, so the scenarios after it are not blamed. The app under test logs to `dist/e2e/logs/`, never to your own logs. ✔ passed, ✖ failed, – skipped (not possible on this Mac right now: the
app is not installed, a device cannot be recorded from), and **!** a known issue that
showed itself: reported, not counted as a failure (none at the moment).

## What it checks, and how

- **From outside the app.** The runner (`Tests/E2E/Runner`, the `SimpleMuteE2E` tool) records
  from the microphone as a meeting app would. Muted means three things agree: the device's
  own mute, the app's state, and the audio that arrives on every channel, which must be
  exactly zero once what was already captured is through. That is measured from the moment
  of the action (it reports how long, usually under 100 ms). Whether a device can be recorded
  from at all is the runner's own evidence (audio arriving), never the app's answer.
- **Real keys.** The shortcut and the single key are posted as real key events.
- **A test hook** reports the app's state and stands in for things that cannot be caused on
  demand (a broken shortcut, sleep and wake). It is compiled only into `./build.sh --e2e`
  (`dist/e2e/`), listens only when launched with `SIMPLEMUTE_E2E=1`, on a socket only you can
  open, and leaves your browsers' registrations and extension copy alone. The app you
  install has none of it.
- **Google Meet** (`Tests/E2E/meet`): Playwright's own Chromium, headless, with the extension
  loaded and a stand-in Meet page served at `meet.google.com` (`fixture/meet.html`, built
  from what was measured on the real Meet). The real Meet stays on the manual checklist.
- **A site that stops recording while muted** (`Tests/E2E/meet`, `scaler.e2e.js`): the
  same, with a stand-in class page (`fixture/scaler.html`, built from a live class). The
  site stops recording while muted, so
  the page tells the runner when it would record (`@capture on|off`) and the runner records
  or stops, so the app sees a muted class as the real one looks: nothing recording. Checks
  that the call, the mute and the icon hold through that, and end when the class is left.
- **Zoom and Teams** are stood in for by a small app (`Tests/E2E/StandIn`): the same control,
  found and pressed through Accessibility, as late to show a change and as quick to follow the
  microphone as was measured on the real one. It has no window to see and never comes to the
  front, so neither app opens and you can keep working. What only sometimes happens in the
  real Teams (taking back a mute made in it) happens every time. The runner records from the
  microphone, as the real app would.
  - It only knows what was measured. A new version of Teams or Zoom that moves the control or
    behaves differently shows only with `--real`.
  - Typing or clicking can end a shortcut the test is holding; it is then held again.
  - `handover-mute` and `late-label` need moments the real apps cannot be made to hit, so they
    run with the stand-ins only, and are skipped with `--real`.
- **With `--real`**, Zoom and Teams start a solo meeting through Accessibility, camera off, then
  end it. Each is opened once, and quit after the last scenario that needs it if the test
  started it. They are skipped, not failed, when the app is not installed or not signed in.
  They come to the front, so leave the Mac alone meanwhile. What fails is remembered
  apart, for `./e2e.sh --failed --real`.
  - Ending the meeting is checked: it is retried until the app and SimpleMuteMac both say
    it is over, and the scenario fails if it never is.
  - An app the test started that will not quit is killed. A copy you had running is never
    killed; the scenario fails and asks you to end the meeting yourself.
  - `teams` and `teams-race` run in one Teams meeting when both are chosen.
  - Both also hold the shortcut to talk. That setting is switched on in the copy under test
    only, in memory; yours is not touched.
  - `two-meetings` joins Zoom on top of Teams, leaves it while muted, and checks that Teams
    takes over.
  - Between steps the runner waits until the app says it is done pressing and checking the
    meeting app, rather than for a fixed time.
  - Teams joins with the microphone as you last joined. If that is off, it is turned on
    inside the meeting, which Teams does not remember, so your setting stays.
  - If Zoom says a meeting is already in progress, the scenario is skipped and asks you to
    end it: it is never ended from here, as it may be yours, on another device.
- **Updates** (`update`): a copy of the test build, stamped 99.0.0 and zipped as a release
  is, served from this Mac (`python3 -m http.server` on 127.0.0.1) with a manifest signed by
  a key made for the run. Only an e2e build launched with that feed and key looks anywhere
  but GitHub. The app under test is a copy in a temporary folder, so installing replaces
  that copy. Checked: a wrong signature and a changed zip are refused; no install while
  muted or during a call; a downloaded app swapped for another ad-hoc-signed one is
  refused; a failure after the swap, and a new version that never starts, both put the old
  app back; and the install relaunches as 99.0.0 from the same place.

- **Logs** (`logs`): the app logs one file per launch to the folder it was given; old and
  oversized files seeded there are pruned, the file in use and a file the app did not write
  are kept; a snapshot after a mute is one line, and lists every device with verbose
  logging on; a diagnostics export holds `summary.txt` and `log.txt` with only the last
  hour, whole entries with their UTC offset, and `context.txt` with a launch line from
  before it; the home folder, a name and a Bluetooth address are taken out, and a file the
  app did not write is left out. Your own verbose logging setting is put back afterwards.

## Setting up

Once, for the terminal you run it from:

- **Microphone** and **Accessibility** in System Settings › Privacy & Security.
- For Meet: `cd Tests/E2E/meet && npm install && npx playwright install chromium`.

Playwright and its browser are for these tests only; nothing here ships with the app.

## Still checked by hand

Before a release: a real call in Teams, Zoom and WhatsApp; AirPods connected mid-call; a
real sleep and wake while muted; the real web meetings; how the icons look.
