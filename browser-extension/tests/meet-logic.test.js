// node --test browser-extension/tests
const test = require("node:test");
const assert = require("node:assert/strict");
require("../lib/meet-logic.js");
const { pickMic, createController, VERIFY_MS, MAX_CLICKS, RECONCILE_MS } = globalThis.SimpleMuteMeet;

// A Meet page whose button follows clicks: at once while visible, and only when it is
// visible again while hidden, as measured in Edge.
function fakePage({ inCall = true, muted = false, visible = true, follows = true } = {}) {
  const page = {
    inCall, visible, real: muted, shown: muted, clicks: 0, follows,
    api: {
      inCall: () => page.inCall,
      visible: () => page.visible,
      readMuted: () => (page.inCall ? page.shown : null),
      click: () => {
        if (!page.inCall) return false;
        page.clicks += 1;
        if (page.follows) page.real = !page.real;
        if (page.visible) page.shown = page.real;
        return true;
      },
    },
    show() { page.visible = true; page.shown = page.real; },
    hide() { page.visible = false; },
  };
  return page;
}

function harness(options) {
  const page = fakePage(options);
  const sent = [];
  let now = 0;
  let timers = [];
  const controller = createController({
    page: page.api,
    send: (m) => sent.push(m),
    setTimer: (fn, ms) => { const t = { fn, at: now + ms }; timers.push(t); return t; },
    clearTimer: (t) => { timers = timers.filter((x) => x !== t); },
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
  return { page, sent, controller, advance, take: () => sent.splice(0) };
}

const el = (attrs) => ({ getAttribute: (name) => attrs[name] ?? null });

test("the microphone is the button labelled so, else the first", () => {
  const camera = el({ "aria-label": "Turn off camera", "data-is-muted": "false" });
  const mic = el({ "aria-label": "Turn off microphone", "data-is-muted": "false" });
  assert.equal(pickMic([camera, mic]), mic);
  const first = el({ "aria-label": "Désactiver le micro" });
  assert.equal(pickMic([first, el({ "aria-label": "Désactiver la caméra" })]), first);
  assert.equal(pickMic([]), null);
});

test("joining is a first reading; leaving says so", () => {
  const h = harness({ muted: true });
  h.controller.evaluate();
  assert.deepEqual(h.take(), [{ type: "state", muted: true, cause: "first", confirmed: true }]);
  h.page.inCall = false;
  h.controller.evaluate();
  assert.deepEqual(h.take(), [{ type: "left" }]);
});

test("the pre-join screen is not a meeting", () => {
  const h = harness({ inCall: false });
  h.controller.evaluate();
  assert.deepEqual(h.take(), []);
});

test("a change made in Meet is reported as in-app", () => {
  const h = harness();
  h.controller.evaluate();
  h.take();
  h.page.api.click();
  h.controller.evaluate();
  assert.deepEqual(h.take(), [{ type: "state", muted: true, cause: "inApp", confirmed: true }]);
});

test("a command clicks only when Meet shows otherwise, and is confirmed by reading back", () => {
  const h = harness({ muted: true });
  h.controller.evaluate();
  h.take();
  h.controller.setMute(1, true);
  assert.equal(h.page.clicks, 0, "already muted: no click");
  assert.deepEqual(h.take(), [{ type: "ack", serial: 1, result: "shown" }]);

  h.controller.setMute(2, false);
  assert.equal(h.page.clicks, 1);
  h.controller.evaluate();
  assert.deepEqual(h.take(), [
    { type: "ack", serial: 2, result: "shown" },
    { type: "state", muted: false, cause: "command", confirmed: true, serial: 2 },
  ]);
  h.advance(VERIFY_MS);
  assert.equal(h.page.clicks, 1, "no second click once shown");
});

test("a click Meet ignores is retried, then given up", () => {
  const h = harness({ follows: false });
  h.controller.evaluate();
  h.take();
  h.controller.setMute(1, true);
  h.advance(VERIFY_MS * MAX_CLICKS);
  assert.equal(h.page.clicks, MAX_CLICKS);
  assert.deepEqual(h.take(), [{ type: "ack", serial: 1, result: "gaveUp" }]);
});

test("hidden: clicks go by the assumed state, and the real one is read once visible", () => {
  const h = harness();
  h.controller.evaluate();
  h.take();
  h.page.hide();
  h.controller.evaluate();

  h.controller.setMute(1, true);
  assert.equal(h.page.clicks, 1);
  assert.deepEqual(h.take(), [
    { type: "state", muted: true, cause: "command", confirmed: false, serial: 1 },
    { type: "ack", serial: 1, result: "unconfirmed" },
  ]);
  h.controller.setMute(2, true);
  assert.equal(h.page.clicks, 1, "assumed muted already: no second click, which would unmute");
  h.take();

  h.controller.setMute(3, false);
  assert.equal(h.page.clicks, 2);
  assert.equal(h.page.real, false);
  h.take();

  // Visible again: nothing is read until Meet has repainted, then it matches.
  h.page.show();
  h.controller.evaluate();
  assert.deepEqual(h.take(), []);
  h.advance(RECONCILE_MS);
  assert.deepEqual(h.take(), []);
  assert.equal(h.controller.state.confirmed, true);
});

test("hidden: a state other than assumed shows as a first reading once visible", () => {
  const h = harness();
  h.controller.evaluate();
  h.page.hide();
  h.controller.setMute(1, true);
  h.page.real = false; // changed by something else while hidden, say a host
  h.take();
  h.page.show();
  h.controller.evaluate();
  h.advance(RECONCILE_MS);
  assert.deepEqual(h.take(), [{ type: "state", muted: false, cause: "first", confirmed: true }]);
});

test("a stale repaint right after becoming visible is not taken for a change in Meet", () => {
  const h = harness();
  h.controller.evaluate();
  h.page.hide();
  h.controller.setMute(1, true);
  h.take();
  h.page.visible = true; // visible, but Meet has not repainted: still shows live
  h.controller.evaluate();
  assert.deepEqual(h.take(), [], "no in-app unmute from the old picture");
  h.page.shown = h.page.real;
  h.advance(RECONCILE_MS);
  assert.deepEqual(h.take(), []);
});

test("a check answers only from what was read", () => {
  const h = harness({ muted: true });
  h.controller.evaluate();
  h.take();
  h.controller.check(1);
  h.page.hide();
  h.controller.setMute(2, false);
  h.take();
  h.controller.check(3);
  assert.deepEqual(h.take(), [{ type: "checked", id: 3, reading: "unknown" }]);
});

test("a command outside a meeting is answered, not held", () => {
  const h = harness({ inCall: false });
  h.controller.setMute(1, true);
  assert.deepEqual(h.take(), [{ type: "ack", serial: 1, result: "noCall" }]);
});

test("resync reports the state again as a first reading", () => {
  const h = harness({ muted: true });
  h.controller.evaluate();
  h.take();
  h.controller.resync();
  assert.deepEqual(h.take(), [{ type: "state", muted: true, cause: "first", confirmed: true }]);
});

test("a change in Meet not reported yet is reported before a command finds it", () => {
  const h = harness();
  h.controller.evaluate();
  h.take();
  h.page.real = h.page.shown = true; // Meet muted itself just after joining
  h.controller.setMute(1, true);
  assert.equal(h.page.clicks, 0);
  assert.deepEqual(h.take(), [
    { type: "state", muted: true, cause: "inApp", confirmed: true },
    { type: "ack", serial: 1, result: "shown" },
  ]);
});
