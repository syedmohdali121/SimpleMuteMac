// content/page.js itself, on a stand-in page with a slow button, a clock of its own and an
// app that answers as SimpleMuteMac does. For what the browser tests cannot do: headless
// Chromium never hides a tab.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs"), path = require("node:path"), vm = require("node:vm");

const scripts = ["lib/mute-logic.js", "lib/sites.js", "content/page.js"]
  .map((file) => fs.readFileSync(path.join(__dirname, "..", file), "utf8"));

// A Bosscoder session whose button shows a click `confirmMs` after it: the opposite of what it
// was when clicked, or (`flips`) of what it is by then, which is not known of the real one.
// `lateTimers`: they run on whole seconds, as in a background tab.
function session({ muted, confirmMs, flips = false, lateTimers = false }) {
  let now = 0, timers = [], nextTimer = 1, request = 0, serial = 0, toPage = null, observed = null;
  const setTimer = (fn, ms, every) => { timers.push({ id: nextTimer, at: now + ms, fn, every }); return nextTimer++; };
  const listeners = {};
  const s = { muted, micMuted: muted, clicks: 0, visibility: "visible" };
  const toggle = () => {
    const next = !s.muted;
    setTimer(() => s.change(flips ? !s.muted : next), confirmMs);
  };
  s.change = (muted) => { s.muted = muted; observed(); };
  s.later = (muted, ms) => setTimer(() => s.change(muted), ms);
  const mic = {
    getAttribute: () => null,
    querySelector: () => ({ getAttribute: () => (s.muted ? "audio_off_btn" : "audio_on_btn") }),
    click: () => { s.clicks += 1; toggle(); },
  };
  const document = {
    get visibilityState() { return s.visibility; },
    documentElement: {},
    querySelectorAll: (selector) => (selector.includes("audio_btn") ? [mic] : []),
    querySelector: () => ({}),
    addEventListener: (type, fn) => { listeners[type] = fn; },
    removeEventListener() {},
  };
  const command = (muted) => toPage({ type: "setMute", request: ++request, serial, muted });
  // The app: follows the user's changes, and mutes the site back when it goes live otherwise.
  const receive = (message) => {
    if (message.type !== "state" || (message.serial ?? serial) !== serial || message.muted === s.micMuted) return;
    if (message.cause === "inApp" || (message.cause === "first" && message.muted)) s.micMuted = message.muted;
    else if (message.cause === "first") command(true);
  };
  const context = vm.createContext({
    document, console,
    location: { hostname: "video.bosscoderacademy.com", pathname: "/meeting/1/teacher" },
    window: { addEventListener: (type, fn) => { listeners[type] = fn; } },
    performance: { now: () => now }, Date: { now: () => now },
    setTimeout: (fn, ms) => setTimer(fn, lateTimers ? Math.ceil((now + ms) / 1000) * 1000 - now : ms), clearTimeout: (id) => { timers = timers.filter((t) => t.id !== id); },
    setInterval: (fn, ms) => setTimer(fn, ms, ms), clearInterval() {},
    MutationObserver: class { constructor(fn) { observed = fn; } observe() {} disconnect() {} },
    chrome: { runtime: { id: "x", connect: () => ({
      postMessage: receive, onMessage: { addListener: (fn) => { toPage = fn; } }, onDisconnect: { addListener() {} },
    }) } },
  });
  for (const script of scripts) vm.runInContext(script, context);
  s.run = (ms) => {
    const end = now + ms;
    for (;;) {
      const due = timers.filter((t) => t.at <= end).sort((a, b) => a.at - b.at)[0];
      if (!due) break;
      now = due.at;
      if (due.every) due.at += due.every; else timers = timers.filter((t) => t !== due);
      due.fn();
    }
    now = end;
  };
  s.shortcut = () => { s.micMuted = !s.micMuted; serial += 1; command(s.micMuted); };
  s.muteKey = () => {
    listeners.keydown({ isTrusted: true, metaKey: true, ctrlKey: false, altKey: false, shiftKey: false, key: "d" });
    toggle();
  };
  s.tab = (visibility) => { s.visibility = visibility; listeners.visibilitychange(); };
  s.run(2000);
  return s;
}

const both = (s) => ({ site: s.muted, microphone: s.micMuted });
const all = (muted) => ({ site: muted, microphone: muted });

for (const confirmMs of [60, 300, 1200, 2500]) {
  test(`hidden tab, clicks shown after ${confirmMs} ms: two quick opposite shortcuts end as the last asked`, () => {
    for (const muted of [true, false]) {
      const s = session({ muted, confirmMs });
      s.tab("hidden");
      s.run(1000);
      s.shortcut();
      s.run(40);
      s.shortcut();
      s.run(10000);
      assert.deepEqual(both(s), all(muted));
    }
  });

  test(`hidden tab, clicks shown after ${confirmMs} ms: shown before the click is, nothing is undone`, () => {
    for (const muted of [true, false]) {
      const s = session({ muted, confirmMs });
      s.tab("hidden");
      s.run(1000);
      s.shortcut();
      s.run(30);
      s.tab("visible");
      s.run(10000);
      assert.deepEqual(both(s), all(!muted));
      assert.equal(s.clicks, 1, "never clicked again before its time is up");
    }
  });

  test(`⌘D shown after ${confirmMs} ms is the user's, with the tab left at once or not`, () => {
    for (const muted of [true, false]) {
      for (const leave of [true, false]) {
        const s = session({ muted, confirmMs });
        s.muteKey();
        s.run(20);
        if (leave) s.tab("hidden");
        s.run(6000);
        assert.deepEqual(both(s), all(!muted), "followed without waiting for the tab to be shown");
        if (leave) s.tab("visible");
        s.run(6000);
        assert.deepEqual(both(s), all(!muted));
      }
    }
  });
}

test("a button that flips with each click is clicked once, however slow", () => {
  for (const visibility of ["visible", "hidden"]) {
    for (const muted of [true, false]) {
      const s = session({ muted, confirmMs: 2500, flips: true });
      s.tab(visibility);
      s.run(1000);
      s.shortcut();
      s.run(60000);
      assert.deepEqual({ ...both(s), clicks: s.clicks }, { ...all(!muted), clicks: 1 });
    }
  }
});

test("timers a second late in a background tab: a slow unmute of the user's still counts", () => {
  const s = session({ muted: true, confirmMs: 2500, lateTimers: true });
  s.run(550); // so that the next whole second is over 3 s after the key
  s.muteKey();
  s.run(20);
  s.tab("hidden");
  s.run(8000);
  assert.deepEqual(both(s), all(false));
});

test("a host's mute right after a click of ours lands is not clicked away", () => {
  const s = session({ muted: true, confirmMs: 60 });
  s.tab("hidden");
  s.run(1000);
  s.shortcut();
  s.later(true, 80);
  s.run(10000);
  assert.deepEqual({ ...both(s), clicks: s.clicks }, { ...all(true), clicks: 1 });
});

test("a click of the user's undone at once does not speak for a later unmute", () => {
  const s = session({ muted: true, confirmMs: 60 });
  s.muteKey();
  s.later(true, 80);
  s.later(false, 1700);
  s.run(10000);
  assert.deepEqual(both(s), all(true));
});

test("a host's mute in a hidden tab mutes the microphone at once", () => {
  const s = session({ muted: false, confirmMs: 60 });
  s.tab("hidden");
  s.run(1000);
  s.muted = true;
  s.run(1500);
  assert.deepEqual(both(s), all(true));
});

test("an unmute no one made is still muted back, hidden or not", () => {
  for (const visibility of ["visible", "hidden"]) {
    const s = session({ muted: true, confirmMs: 60 });
    s.tab(visibility);
    s.run(1000);
    s.muted = false;
    s.run(5000);
    assert.deepEqual(both(s), all(true));
  }
});
