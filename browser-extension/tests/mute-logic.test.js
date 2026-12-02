// node --test browser-extension/tests/*.test.js
const test = require("node:test");
const assert = require("node:assert/strict");
require("../lib/mute-logic.js");
require("../lib/sites.js");
const { createController, VERIFY_MS, MAX_CLICKS, RECONCILE_MS, OWN_CLICK_MS } = globalThis.SimpleMuteWeb;
const { pickMic } = globalThis.SimpleMuteSites;

// A Meet page. `real` is Meet's mute, `shown` what its button says. A click flips `real`
// (unless Meet ignores it); while visible Meet repaints at once, or only on paint() when
// `autoPaint` is off; while hidden it repaints when shown again, as measured in Edge.
function fakePage({ inCall = true, muted = false, visible = true, follows = true, autoPaint = true,
                   readsWhileHidden = false } = {}) {
  const page = {
    inCall, visible, real: muted, shown: muted, clicks: 0, follows, autoPaint, gesture: false, gestureFrom: null,
    api: {
      // The user acted on the microphone while Meet showed `gestureFrom`; it authorises the
      // change away from that, once.
      dropGesture: () => { page.gesture = false; },
      takeGesture: (toMuted) => {
        if (!page.gesture || page.gestureFrom === toMuted) return false;
        const ok = page.gestureFrom === !toMuted;
        page.gesture = false;
        return ok;
      },
      inCall: () => page.inCall,
      visible: () => page.visible,
      readMuted: () => (page.inCall ? page.shown : null),
      // A site whose button stays current while hidden: what it really shows.
      readHidden: () => (readsWhileHidden && page.inCall ? page.real : null),
      click: () => {
        if (!page.inCall) return false;
        page.clicks += 1;
        if (page.follows) page.real = !page.real;
        if (page.visible && page.autoPaint) page.shown = page.real;
        return true;
      },
    },
    paint() { page.shown = page.real; },
    // The user really clicks Meet's microphone button.
    press() { page.gesture = true; page.gestureFrom = page.shown; page.api.click(); },
    show() { page.visible = true; page.shown = page.real; },
    hide() { page.visible = false; },
  };
  return page;
}

function harness(options) {
  const page = fakePage(options);
  const sent = [];
  let now = 1000;
  let timers = [];
  const controller = createController({
    page: page.api,
    send: (m) => sent.push(m),
    setTimer: (fn, ms) => { const t = { fn, at: now + ms }; timers.push(t); return t; },
    clearTimer: (t) => { timers = timers.filter((x) => x !== t); },
    now: () => now,
  });
  // Runs each timer at its own time, so one scheduled by another runs too if it falls due.
  const advance = (ms) => {
    const end = now + ms;
    for (;;) {
      const due = timers.filter((t) => t.at <= end).sort((a, b) => a.at - b.at)[0];
      if (!due) break;
      timers = timers.filter((t) => t !== due);
      now = due.at;
      due.fn();
    }
    now = end;
  };
  // Messages as short strings: "inApp muted #3", "seen live assumed", "ack #3 shown".
  const take = () => sent.splice(0).map((m) => {
    if (m.type === "state") {
      return `${m.cause} ${m.muted ? "muted" : "live"}${m.confirmed ? "" : " assumed"}${m.serial === undefined ? "" : ` #${m.serial}`}`;
    }
    if (m.type === "ack") return `ack #${m.request} ${m.result}`;
    if (m.type === "checked") return `checked ${m.id} ${m.reading}`;
    return m.type;
  });
  return { page, sent, controller, advance, take };
}

function joined(options) {
  const h = harness(options);
  h.controller.evaluate();
  h.take();
  return h;
}

const el = (attrs) => ({ getAttribute: (name) => attrs[name] ?? null });

test("the microphone is the button labelled so, else the first", () => {
  const camera = el({ "aria-label": "Turn off camera", "data-is-muted": "false" });
  const mic = el({ "aria-label": "Turn off microphone", "data-is-muted": "false" });
  assert.equal(pickMic([camera, mic]), mic);
  const first = el({ "aria-label": "Désactiver le micro" });
  assert.equal(pickMic([first, el({ "aria-label": "Désactiver la caméra" })]), first);
  assert.equal(pickMic([]), null);
  const fake = el({ "aria-label": "Turn on microphone", "data-is-muted": "true" });
  assert.equal(pickMic([fake, mic, camera]), null, "a second microphone button: none is trusted");
});

test("joining is a first reading with its join time; leaving says so", () => {
  const h = harness({ muted: true });
  h.controller.evaluate();
  assert.equal(h.sent[0].joined, 1000);
  assert.deepEqual(h.take(), ["first muted"]);
  h.page.inCall = false;
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["left"]);
});

test("the pre-join screen is not a meeting", () => {
  const h = harness({ inCall: false });
  h.controller.evaluate();
  assert.deepEqual(h.take(), []);
});

test("a change made in Meet is reported as in-app, under the last command's serial", () => {
  const h = joined();
  h.controller.setMute(5, 5, false);
  h.take();
  h.page.press(); // the user clicked it
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["inApp muted #5"]);
});

test("a command clicks only when Meet shows otherwise, and is confirmed by reading back", () => {
  const h = joined({ muted: true });
  h.controller.setMute(1, 1, true);
  assert.equal(h.page.clicks, 0, "already muted: no click");
  assert.deepEqual(h.take(), ["seen muted #1", "ack #1 shown"], "heard under the new command all the same");

  h.controller.setMute(2, 2, false);
  assert.equal(h.page.clicks, 1);
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["command live #2", "ack #2 shown"]);
  h.advance(VERIFY_MS);
  assert.equal(h.page.clicks, 1, "no second click once shown");
});

test("a click Meet ignores is retried, then given up; a late landing is still ours", () => {
  const h = joined({ follows: false });
  h.controller.setMute(1, 1, true);
  h.advance(VERIFY_MS * MAX_CLICKS);
  assert.equal(h.page.clicks, MAX_CLICKS);
  assert.deepEqual(h.take(), ["ack #1 gaveUp"]);
  h.page.real = h.page.shown = true; // one of them lands after all
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["command muted #1"]);
});

// Tier A review, Phase 4a: unmute then mute before Meet repaints the first click.
test("a newer command waits for the click on its way, and its repaint is not taken for the user", () => {
  const h = joined({ muted: true, autoPaint: false });
  h.controller.setMute(1, 1, false);
  assert.equal(h.page.clicks, 1);
  h.controller.setMute(2, 2, true); // Meet still shows muted: that must not count as done
  assert.deepEqual(h.take(), ["ack #1 superseded"]);
  assert.equal(h.page.clicks, 1);

  h.page.paint(); // the unmute shows
  h.controller.evaluate();
  assert.equal(h.page.clicks, 2, "clicked back to the newer target");
  h.page.paint();
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["command muted #2", "ack #2 shown"]);
  assert.equal(h.page.real, true);
});

test("a repaint landing between the two commands is not taken for the user either", () => {
  const h = joined({ muted: true, autoPaint: false });
  h.controller.setMute(1, 1, false);
  h.page.paint(); // shown, but not yet looked at
  h.controller.setMute(2, 2, true);
  assert.equal(h.page.clicks, 2);
  h.page.paint();
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["ack #1 superseded", "command muted #2", "ack #2 shown"]);
  assert.equal(h.page.real, true);
});

test("hidden: clicks go by the assumed state, and the real one is read once visible", () => {
  const h = joined();
  h.page.hide();
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["seen live assumed"], "hiding is reported: nothing is read from now on");

  h.controller.setMute(1, 1, true);
  assert.equal(h.page.clicks, 1);
  assert.deepEqual(h.take(), ["command muted assumed #1", "ack #1 unconfirmed"]);
  h.controller.setMute(2, 2, true);
  assert.equal(h.page.clicks, 1, "assumed muted already: no second click, which would unmute");
  h.take();
  h.controller.setMute(3, 3, false);
  assert.equal(h.page.clicks, 2);
  assert.equal(h.page.real, false);
  h.take();

  h.page.show();
  h.controller.evaluate();
  assert.deepEqual(h.take(), [], "nothing read before Meet has repainted");
  h.advance(RECONCILE_MS);
  assert.deepEqual(h.take(), ["seen live #3"]);
  assert.equal(h.controller.state.confirmed, true);
});

test("hidden: a change made by something else shows as a first reading once visible", () => {
  const h = joined();
  h.page.hide();
  h.controller.evaluate();
  h.page.real = true; // a host mutes you while the tab is hidden
  h.take();
  h.page.show();
  h.controller.evaluate();
  h.advance(RECONCILE_MS);
  assert.deepEqual(h.take(), ["first muted"], "an observation, not a change made in Meet");
});

test("hidden, on a site that keeps its button current: a command reads it before clicking", () => {
  const h = joined({ readsWhileHidden: true });
  h.page.hide();
  h.controller.evaluate();
  h.take();
  h.page.real = true; // muted in the page just before the tab was hidden
  h.controller.setMute(1, 1, true);
  assert.equal(h.page.clicks, 0, "already muted: clicking would turn it live");
  assert.deepEqual(h.take(), ["inApp muted assumed", "command muted assumed #1", "ack #1 unconfirmed"]);
  h.controller.setMute(2, 2, false);
  assert.equal(h.page.clicks, 1);
  assert.equal(h.page.real, false);
});

test("hidden, on a site that keeps its button current: a click of ours on its way is not re-read", () => {
  const h = joined({ readsWhileHidden: true, follows: false });
  h.page.hide();
  h.controller.evaluate();
  h.controller.setMute(1, 1, true);
  assert.equal(h.page.clicks, 1);
  h.take();
  h.controller.setMute(2, 2, true);
  assert.equal(h.page.clicks, 1, "the page not showing our click yet does not make it click again");
});

test("hidden, on a site that keeps its button current: a click seen landing is no longer ours", () => {
  const h = joined({ readsWhileHidden: true, muted: true });
  h.page.hide();
  h.controller.evaluate();
  h.controller.setMute(1, 1, false);
  assert.equal(h.page.real, false, "unmuted in the background");
  h.controller.evaluate(); // the page shows our click: it has landed
  h.page.real = true; // then the site mutes itself
  h.advance(1000);
  h.take();
  h.controller.setMute(2, 2, true);
  assert.equal(h.page.clicks, 1, "already muted: a click would turn it live");
  assert.equal(h.page.real, true);
});

test("hidden in the middle of a command: the click is taken to have landed", () => {
  const h = joined({ autoPaint: false });
  h.controller.setMute(1, 1, true);
  h.page.hide();
  h.advance(VERIFY_MS);
  assert.deepEqual(h.take(), ["command muted assumed #1", "ack #1 unconfirmed"]);
  h.controller.setMute(2, 2, true);
  assert.equal(h.page.clicks, 1, "a second mute does not click it live again");
});

test("a stale repaint right after becoming visible is not taken for a change in Meet", () => {
  const h = joined();
  h.page.hide();
  h.controller.setMute(1, 1, true);
  h.take();
  h.page.visible = true; // visible, but Meet has not repainted: still shows live
  h.controller.evaluate();
  assert.deepEqual(h.take(), [], "no in-app unmute from the old picture");
  h.page.shown = h.page.real;
  h.advance(RECONCILE_MS);
  assert.deepEqual(h.take(), ["seen muted #1"]);
});

test("a change in Meet not reported yet goes out before the command that finds it", () => {
  const h = joined();
  h.controller.setMute(1, 1, false);
  h.take();
  h.page.real = h.page.shown = true; // Meet muted itself just after joining
  h.controller.setMute(2, 2, true);
  assert.equal(h.page.clicks, 0);
  assert.deepEqual(h.take(), ["inApp muted #1", "seen muted #2", "ack #2 shown"]);
});

test("a check answers only from what was read", () => {
  const h = joined({ muted: true, autoPaint: false });
  h.controller.check(1);
  h.controller.setMute(2, 2, false);
  h.controller.check(3);
  h.take();
  h.page.paint();
  h.controller.evaluate();
  h.page.hide();
  h.controller.evaluate();
  h.take();
  h.controller.check(4);
  assert.deepEqual(h.take(), ["checked 4 unknown"]);
  const fresh = joined({ muted: true });
  fresh.controller.check(1);
  fresh.page.autoPaint = false;
  fresh.controller.setMute(2, 2, false);
  fresh.take();
  fresh.controller.check(3);
  assert.deepEqual(fresh.take(), ["checked 3 pressing"]);
});

test("a command outside a meeting is answered, not held", () => {
  const h = harness({ inCall: false });
  h.controller.setMute(1, 1, true);
  assert.deepEqual(h.take(), ["ack #1 noCall"]);
});

test("losing the app drops any retry still to come", () => {
  const h = joined({ follows: false });
  h.controller.setMute(1, 1, true);
  h.controller.disconnected();
  h.advance(VERIFY_MS * MAX_CLICKS);
  assert.equal(h.page.clicks, 1);
});

test("resync reports the state again as a first reading", () => {
  const h = joined({ muted: true });
  h.controller.resync();
  assert.deepEqual(h.take(), ["first muted"]);
});

// Security review, Phase 4a: a script on meet.google.com (another extension, say) can click
// Meet's button or edit it. It cannot fake a trusted gesture, so it cannot unmute anyone.
test("an unmute without a real gesture is only an observation; a mute is always followed", () => {
  const h = joined({ muted: true });
  h.page.api.click(); // a script clicks Meet's button
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["first live"], "the app mutes Meet back to a muted microphone");
  h.page.api.click();
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["inApp muted"], "a mute is safe to follow from anyone");
  h.page.press();
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["inApp live"], "the user's own unmute is followed");
  h.page.api.click(); // muted again by a script: followed
  h.controller.evaluate();
  h.page.api.click(); // and live again, on the gesture already used up
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["inApp muted", "first live"], "one gesture, one change");
});

// Round 2: a superseded click that timed out, or one whose command was cancelled, still
// shows later; that repaint is ours, not the user's.
test("a click whose command timed out or was cancelled is still ours when it shows", () => {
  const h = joined({ muted: true, autoPaint: false });
  h.controller.setMute(1, 1, false);
  h.controller.setMute(2, 2, true);
  h.advance(VERIFY_MS); // Meet has not repainted: still shows muted, the newer target
  assert.deepEqual(h.take(), ["ack #1 superseded", "command muted #2", "ack #2 shown"]);
  h.page.paint(); // the unmute shows at last
  h.page.gesture = true; // even right after the user did something in the page
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["command live #2"], "filed as ours, never as an in-Meet unmute");

  const c = joined({ muted: true, autoPaint: false });
  c.controller.setMute(1, 1, false);
  c.controller.cancel(1);
  c.page.paint();
  c.controller.evaluate();
  assert.deepEqual(c.take(), ["command live #1"]);
});

test("after giving up, a mute the user makes is still followed", () => {
  const h = joined({ muted: true, follows: false });
  h.controller.setMute(1, 1, false); // an unmute Meet will not take
  h.advance(VERIFY_MS * MAX_CLICKS);
  assert.deepEqual(h.take(), ["ack #1 gaveUp"]);
  h.page.follows = true;
  h.page.press(); // the user unmutes in Meet: what the app asked for
  h.controller.evaluate();
  h.page.press(); // then mutes again
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["inApp live #1", "inApp muted #1"], "both the user's, and followed");
});

// Round 2: a command in the moment after the tab is visible again waits for a fresh read,
// rather than clicking from an assumption that may be stale.
test("a command just after the tab is visible again waits for the fresh read", () => {
  const h = joined();
  h.page.hide();
  h.controller.evaluate();
  h.page.real = true; // a host muted you while hidden
  h.take();
  h.page.visible = true; // visible, not yet repainted
  h.controller.evaluate();
  h.controller.setMute(1, 1, true);
  assert.equal(h.page.clicks, 0, "no click from the stale picture");
  h.page.shown = h.page.real;
  h.advance(RECONCILE_MS);
  assert.equal(h.page.clicks, 0, "already muted once read");
  assert.deepEqual(h.take(), ["first muted", "seen muted #1", "ack #1 shown"],
                   "the read before the command carries no serial of its");
});

// Round 2: verification that finds no button must not leave the command hanging.
test("a button missing at verification is looked for again, then given up", () => {
  const h = joined({ autoPaint: false });
  h.controller.setMute(1, 1, true);
  const read = h.page.api.readMuted;
  h.page.api.readMuted = () => null;
  h.advance(VERIFY_MS * 3);
  assert.deepEqual(h.take(), ["ack #1 noCall"]);
  h.page.api.readMuted = read;
  h.controller.check(2);
  assert.deepEqual(h.take(), ["checked 2 live"], "no command left pressing");
});

test("an unseen click of ours stops being expected after a while", () => {
  const h = joined({ muted: true, autoPaint: false });
  h.controller.setMute(1, 1, false);
  h.controller.cancel(1);
  h.advance(OWN_CLICK_MS + 1);
  h.page.paint();
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["first live #1"], "unattributed, and no gesture: an observation");
});

// Round 3: re-checking a tab that is visible again must not forget a click still on its way.
test("a click still on its way stays ours through the re-check after the tab is shown", () => {
  const h = joined({ muted: true, autoPaint: false });
  h.controller.setMute(1, 1, false);
  h.controller.setMute(2, 2, true);
  h.advance(VERIFY_MS); // the mute is shown; the unmute click has not repainted yet
  h.page.hide();
  h.controller.evaluate();
  h.page.visible = true;
  h.controller.evaluate();
  h.advance(RECONCILE_MS); // Meet still shows muted
  h.take();
  h.page.paint(); // the old unmute lands at last
  h.page.gesture = true;
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["command live #2"], "ours, never an in-Meet unmute");
});

test("a newer command replaces one waiting for the fresh read", () => {
  const h = joined();
  h.page.hide();
  h.controller.evaluate();
  h.page.visible = true; // visible, not yet re-read
  h.controller.evaluate();
  h.controller.setMute(1, 1, true); // waits
  h.page.hide();
  h.controller.setMute(2, 2, false); // newer, while hidden again
  h.controller.evaluate();
  h.page.show();
  h.controller.evaluate();
  h.advance(RECONCILE_MS);
  assert.equal(h.page.real, false, "the older mute never ran");
  assert.equal(h.controller.state.lastSerial, 2);
});

test("the read before a waiting command is not filed as that command's result", () => {
  const h = joined();
  h.controller.setMute(1, 1, false);
  h.take();
  h.page.hide();
  h.controller.evaluate();
  h.page.real = true; // muted by a host while hidden
  h.page.visible = true;
  h.controller.evaluate();
  h.controller.setMute(2, 2, false);
  h.page.shown = h.page.real;
  h.advance(RECONCILE_MS);
  h.controller.evaluate(); // the waiting unmute's click shows
  assert.deepEqual(h.take(), ["seen live assumed #1", "first muted #1", "command live #2", "ack #2 shown"],
                   "the read before it is filed under the command before; only its result under #2");
  assert.equal(h.page.real, false);
});

test("after a failed mute and a newer unmute, a mute made in Meet is followed", () => {
  const h = joined({ follows: false });
  h.controller.setMute(1, 1, true);
  h.advance(VERIFY_MS * MAX_CLICKS); // gave up; Meet still live
  h.controller.setMute(2, 2, false); // nothing to click
  h.take();
  h.page.follows = true;
  h.page.press(); // the user mutes in Meet
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["inApp muted #2"]);
});

// Final check: a gesture to mute must not authorise a script's unmute right after it.
test("a gesture is used up by the next change, and only authorises the way it went", () => {
  const h = joined();
  h.page.press(); // the user mutes
  h.controller.evaluate();
  h.page.api.click(); // a script flips it live within the second
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["inApp muted", "first live"], "the script's unmute is only observed");

  const g = joined({ muted: true });
  g.page.gesture = true;
  g.page.gestureFrom = false; // a gesture made while Meet showed live: one to mute
  g.page.api.click(); // a script turns Meet live
  g.controller.evaluate();
  assert.deepEqual(g.take(), ["first live"], "a gesture toward muted does not authorise live");
});

test("an old click of ours landing against the newest command is clicked back", () => {
  const h = joined({ muted: true, autoPaint: false });
  h.controller.setMute(1, 1, false);
  h.controller.setMute(2, 2, true);
  h.advance(VERIFY_MS); // the mute is shown; the unmute click has not shown yet
  h.take();
  h.page.paint(); // it shows: Meet live, but the newest command wants muted
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["command live #2"], "ours, not the user's");
  assert.equal(h.page.clicks, 2, "clicked back");
  h.page.paint();
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["command muted #2"], "back where the newest command wants it");
  assert.equal(h.page.real, true);
});

test("an old mute of ours landing after a newer unmute is not followed as the user's", () => {
  const h = joined({ autoPaint: false });
  h.controller.setMute(1, 1, true);
  h.controller.cancel(1);
  h.controller.setMute(2, 2, false); // Meet still shows live: nothing to click
  h.take();
  h.page.paint(); // the cancelled mute shows at last
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["command muted #2"]);
  h.page.paint();
  h.controller.evaluate();
  assert.equal(h.page.real, false, "clicked back to live");
});

test("cancelling a waiting command still moves the tab's serial on", () => {
  const h = joined();
  h.controller.setMute(1, 1, false);
  h.page.hide();
  h.controller.evaluate();
  h.page.visible = true;
  h.controller.evaluate();
  h.controller.setMute(2, 2, true); // waits for the fresh read
  h.controller.cancel(2);
  h.take();
  h.page.shown = h.page.real;
  h.advance(RECONCILE_MS);
  h.page.press();
  h.controller.evaluate();
  assert.deepEqual(h.take().slice(-1), ["inApp muted #2"]);
});

// PR #13 review (Copilot).
test("a gesture is used up by a change found on the fresh read after the tab is shown", () => {
  const h = joined({ muted: true });
  h.page.hide();
  h.controller.evaluate();
  h.page.visible = true;
  h.page.gesture = true; // ⌘D while Meet showed muted, inside the re-check window
  h.page.gestureFrom = true;
  h.page.real = h.page.shown = false;
  h.controller.evaluate();
  h.advance(RECONCILE_MS);
  h.controller.setMute(1, 1, true); // the app mutes Meet back
  h.controller.evaluate();
  h.take();
  h.page.api.click(); // a script turns it live within the second
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["first live #1"], "the leftover gesture does not make it the user's");
});

test("a late click of ours showing just before a command: its correction becomes that command", () => {
  const h = joined({ autoPaint: false });
  h.controller.setMute(1, 1, true);
  h.controller.cancel(1);
  h.controller.setMute(2, 2, false); // Meet still shows live: nothing to click
  h.take();
  h.page.paint(); // the mute shows, not yet looked at
  h.controller.setMute(3, 3, false);
  assert.equal(h.page.clicks, 2, "one click back, not two");
  h.page.paint();
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["command muted #2", "command live #3", "ack #3 shown"]);
  assert.equal(h.page.real, false);
});

for (const [name, revoke] of [
  ["cancelled", (c) => c.cancel(2)],
  ["the app gone", (c) => c.disconnected()],
]) {
  test(`with the newest command ${name}, a late click of ours is not clicked back`, () => {
    const h = joined({ autoPaint: false });
    h.controller.setMute(1, 1, true);
    h.controller.setMute(2, 2, false); // the mute click is still on its way
    revoke(h.controller);
    h.take();
    h.page.paint();
    h.controller.evaluate();
    assert.equal(h.take()[0].split(" ").slice(0, 2).join(" "), "command muted", "still ours");
    assert.equal(h.page.clicks, 1, "the tab is let go: no click toward the old target");
  });
}

// Phase 5a e2e: a mute in Meet within the 1.5 s a command waits to verify was clicked back.
test("a real gesture in Meet while a command is on its way is the user's: followed, not clicked back", () => {
  const h = joined();
  h.controller.setMute(1, 1, true);
  h.controller.setMute(2, 2, false); // retargeted: clicked back to live, verify pending
  h.take();
  const clicks = h.page.clicks;
  h.page.press(); // the user mutes in Meet before the verify
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["command live #2", "inApp muted #2", "ack #2 unconfirmed"],
                   "the live our click showed, then the user's mute");
  h.advance(VERIFY_MS * 2);
  h.controller.evaluate();
  assert.equal(h.page.clicks, clicks + 1, "only the user's own click");
  assert.equal(h.page.real, true, "still muted");

  const g = joined();
  g.controller.setMute(1, 1, true);
  g.controller.setMute(2, 2, false);
  g.take();
  g.page.api.click(); // a script, not a person: still the command's to finish
  g.controller.evaluate();
  g.advance(VERIFY_MS);
  assert.equal(g.page.real, false, "clicked back to the app's target");

  const v = joined();
  v.controller.setMute(1, 1, true);
  v.controller.setMute(2, 2, false);
  v.take();
  v.page.press(); // lands just as the verify fires, before any look at the page
  v.advance(VERIFY_MS);
  assert.deepEqual(v.take(), ["command live #2", "inApp muted #2", "ack #2 unconfirmed"], "the verify finds the user's gesture");
  assert.equal(v.page.real, true);

  // Muted and reported so; the unmute's click lands, but before it is looked at the user
  // mutes again. Without the live in between, the app hears no change at all.
  const w = joined({ muted: true });
  w.controller.setMute(1, 1, false);
  w.take();
  w.page.press();
  w.controller.evaluate();
  assert.deepEqual(w.take(), ["command live #1", "inApp muted #1", "ack #1 unconfirmed"]);
});

// Review, round 1.
test("after the user takes over, a host's mute is followed, not clicked back as ours", () => {
  const h = joined();
  h.controller.setMute(1, 1, true); // clicked: muted
  h.page.press(); // the user unmutes before it is looked at
  h.controller.evaluate();
  h.take();
  const clicks = h.page.clicks;
  h.advance(2000);
  h.page.real = h.page.shown = true; // the host mutes the user
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["inApp muted #1"]);
  assert.equal(h.page.clicks, clicks, "no click back to live");
  assert.equal(h.page.real, true);
});

test("a user's mute matching an ignored click of ours is still the user's", () => {
  const h = joined();
  h.page.follows = false;
  h.controller.setMute(1, 1, true); // Meet ignores this click
  h.controller.setMute(2, 2, false); // retargeted to live
  h.page.follows = true;
  h.take();
  h.page.press(); // the user mutes: what the ignored click was to show
  h.controller.evaluate();
  assert.deepEqual(h.take().slice(-2), ["inApp muted #2", "ack #2 unconfirmed"]);
  h.advance(VERIFY_MS * 2);
  h.controller.evaluate();
  assert.equal(h.page.real, true, "not clicked back to live");
});

test("a user's change made before a newer request is said under the older one", () => {
  const h = joined({ muted: true });
  h.controller.setMute(1, 1, false); // clicked: live, not looked at yet
  h.take();
  h.page.press(); // the user mutes
  h.controller.setMute(2, 2, false); // then the app asks for live again
  h.page.paint();
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["command live #1", "inApp muted #1", "ack #1 unconfirmed", "command live #2", "ack #2 shown"]);
  assert.equal(h.page.real, false, "the newer request applies");
});

// Review, round 2: a look before Meet repaints must not use up the user's gesture.
test("a user's mute that Meet paints late is still the user's", () => {
  const h = joined({ autoPaint: false });
  h.page.follows = false;
  h.controller.setMute(1, 1, true); // Meet ignores this click
  h.controller.setMute(2, 2, false); // retargeted to live
  h.page.follows = true;
  h.take();
  h.page.press(); // the user mutes; Meet has not painted it yet
  h.controller.evaluate(); // a look at the unchanged page
  h.page.paint();
  h.controller.evaluate();
  assert.deepEqual(h.take().slice(-2), ["inApp muted #2", "ack #2 unconfirmed"]);
  h.advance(VERIFY_MS * 2);
  h.page.paint();
  h.controller.evaluate();
  assert.equal(h.page.real, true, "not clicked back to live");
});

// Review, round 3: a gesture Meet has not painted yet does not outlive a newer request.
test("a newer request wins over a user's click Meet paints after it arrives", () => {
  const h = joined({ muted: true, autoPaint: false });
  h.page.press(); // the user unmutes in Meet; not painted yet
  h.controller.setMute(1, 1, true); // then asks for mute with the shortcut
  h.take();
  h.page.paint(); // Meet shows the unmute at last
  h.controller.evaluate();
  assert.deepEqual(h.take(), ["first live #1"], "an observation, which the app mutes back; never in-Meet live");

  const c = joined({ muted: true, autoPaint: false });
  c.controller.setMute(1, 1, false); // clicked, not painted
  c.take();
  c.page.press(); // the user... toggles while it is on its way
  c.controller.setMute(2, 2, false); // a newer request for live
  c.page.paint();
  c.controller.evaluate();
  assert.ok(!c.take().some((m) => m.startsWith("inApp muted #2")), "the older gesture does not take over the newer request");
});

// Review, round 3 (Astra): a late repaint settled before a new request is not clicked
// back toward the old target.
test("a late mute of ours showing just before a new mute request stays muted", () => {
  const h = joined({ autoPaint: false });
  h.controller.setMute(1, 1, true); // clicked, not painted
  h.controller.cancel(1);
  h.controller.setMute(2, 2, false); // Meet still shows live: nothing to click
  h.take();
  const clicks = h.page.clicks;
  h.page.paint(); // the old mute shows, not looked at yet
  h.controller.setMute(3, 3, true); // and the app asks for mute again
  assert.equal(h.page.clicks, clicks, "not clicked live toward the old target");
  assert.equal(h.page.real, true);
  assert.deepEqual(h.take().slice(-2), ["seen muted #3", "ack #3 shown"]);
});
