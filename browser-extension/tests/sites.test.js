// node --test browser-extension/tests/*.test.js
const test = require("node:test");
const assert = require("node:assert/strict");
require("../lib/sites.js");
const { SITES, siteFor } = globalThis.SimpleMuteSites;

// Just enough of a page for the sites' selectors: elements with attributes, found by
// attribute presence or exact value, with any of several selectors joined by commas.
const el = (attrs) => ({ attrs, getAttribute: (name) => attrs[name] ?? null });
function fakeDoc(elements) {
  const matches = (e, selector) => {
    const m = selector.trim().match(/^(\w*)\[([\w-]+)(?:="([^"]*)")?\]$/);
    if (!m) throw new Error(`fakeDoc cannot match ${selector}`);
    const [, tag, name, value] = m;
    if (tag && e.attrs.tag !== tag) return false;
    return value === undefined ? name in e.attrs : e.attrs[name] === value;
  };
  const all = (selector) => elements.filter((e) => selector.split(",").some((s) => matches(e, s)));
  return { querySelectorAll: all, querySelector: (selector) => all(selector)[0] ?? null };
}
const at = (pathname) => ({ pathname });

test("each site is found by its host only", () => {
  assert.equal(siteFor("meet.google.com").id, "meet");
  assert.equal(siteFor("www.scaler.com").id, "scaler");
  assert.equal(siteFor("scaler.com"), null);
  assert.equal(siteFor("evil.example"), null);
  const ids = SITES.map((s) => s.id);
  assert.equal(new Set(ids).size, ids.length);
});

test("the manifest injects the content script on every site's hosts, and only those", () => {
  const manifest = require("../manifest.json");
  assert.ok(manifest.description.length <= 132, "Chromium's limit for a description");
  const matches = manifest.content_scripts.flatMap((c) => c.matches).sort();
  assert.deepEqual(matches, SITES.flatMap((s) => s.hosts.map((h) => `https://${h}/*`)).sort());
});

test("Google Meet: data-is-muted, and a meeting needs Leave call", () => {
  const meet = siteFor("meet.google.com");
  const mic = el({ tag: "button", "data-is-muted": "true", "aria-label": "Turn on microphone" });
  const camera = el({ tag: "button", "data-is-muted": "false", "aria-label": "Turn off camera" });
  const leave = el({ tag: "button", "aria-label": "Leave call" });
  const preJoin = fakeDoc([mic, camera]);
  const inMeeting = fakeDoc([mic, camera, leave]);
  assert.equal(meet.micButton(inMeeting), mic);
  assert.equal(meet.readMuted(mic), true);
  assert.equal(meet.readMuted(camera), false);
  assert.equal(meet.readMuted(null), null);
  assert.equal(meet.inCall(preJoin, at("/abc-defg-hij"), meet.micButton(preJoin)), false);
  assert.equal(meet.inCall(inMeeting, at("/abc-defg-hij"), mic), true);
  assert.equal(meet.releasesMic, false);
  assert.equal(meet.isMuteKey({ metaKey: true, ctrlKey: false, altKey: false, shiftKey: false, key: "d" }), true);
  assert.equal(meet.isMuteKey({ metaKey: true, ctrlKey: false, altKey: false, shiftKey: true, key: "D" }), false);
});

// As captured in a live class: the link's data-cy names what a click does.
const scalerMic = (muted) => el({ tag: "a", "data-cy": muted ? "meetings-unmute-audio-button" : "meetings-mute-audio-button" });
const endCall = el({ tag: "a", "data-cy": "meetings-end-call-button" });
const camera = el({ tag: "a", "data-cy": "meetings-camera-close-button" });
const CLASS = at("/meetings/i/cab1234567/live");

test("Scaler: the mic button reads the other way round from its name", () => {
  const scaler = siteFor("www.scaler.com");
  for (const muted of [false, true]) {
    const mic = scalerMic(muted);
    const doc = fakeDoc([mic, camera, endCall]);
    assert.equal(scaler.micButton(doc), mic);
    assert.equal(scaler.readMuted(mic), muted);
    assert.equal(scaler.inCall(doc, CLASS, mic), true);
  }
  assert.equal(scaler.readMuted(camera), null);
  assert.equal(scaler.readMuted(null), null);
  assert.equal(scaler.releasesMic, true);
  assert.equal(scaler.isMuteKey({ metaKey: true, key: "d" }), false);
});

test("Scaler: a class is its page with its leave button", () => {
  const scaler = siteFor("www.scaler.com");
  const mic = scalerMic(false);
  assert.equal(scaler.inCall(fakeDoc([mic, endCall]), at("/academy/mentor-dashboard/todos"), mic), false);
  assert.equal(scaler.inCall(fakeDoc([mic, endCall]), at("/meetings/i/cab1234567/live/"), mic), true);
  assert.equal(scaler.inCall(fakeDoc([mic]), CLASS, mic), false, "no leave button: not in the class");
  assert.equal(scaler.inCall(fakeDoc([endCall]), CLASS, null), true,
    "the mic button redrawn for a moment is no reason to leave the class");
});

test("Scaler: two mic buttons, or none, is no button", () => {
  const scaler = siteFor("www.scaler.com");
  assert.equal(scaler.micButton(fakeDoc([scalerMic(false), scalerMic(true), endCall])), null);
  assert.equal(scaler.micButton(fakeDoc([camera, endCall])), null);
});
