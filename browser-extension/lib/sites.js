// The web meetings the extension keeps in step, one entry each. content/page.js picks the
// entry for the page it runs on and does the rest the same way for every site. Each entry
// only finds and reads the site's microphone button; lib/mute-logic.js decides what to do.
//
// Adding a site: an entry here, its host in manifest.json's content script, a stand-in for
// its button in tests/sites.test.js, and its name in the docs.
//
// Entry: {
//   id, name: shown in the app's menu and the popup,
//   hosts: hostnames the entry is for (manifest.json must match them too),
//   releasesMic: the site stops capturing while muted, so the app keeps the call going
//     while a tab is in a meeting there (a muted class looks like no call at all),
//   readsWhileHidden: the button stays current while the tab is hidden, so a command
//     there reads it rather than going by what was last seen (Meet repaints only once
//     the tab is visible again),
//   currentWhileHidden: measured to show every change while the tab is hidden, so a hidden
//     tab is treated as a visible one. Never on a guess: a click that is not shown is made
//     again, and would undo the first,
//   showsWithinMs: how long the button may take to show a click, where that can be over a
//     second: the user's is theirs for that long, and ours is not made again before,
//   observe: attributes whose change is worth looking at the page again for,
//   micButton(doc): the microphone button, or null when there is none or it is ambiguous,
//   readMuted(button): true, false, or null when it does not say,
//   inCall(doc, location, button): in a meeting, not on a pre-join or other page,
//   isMuteKey(event): the site's own keyboard shortcut for the microphone, if it has one }
(function (root) {
  "use strict";

  // Meet's microphone control among the elements carrying data-is-muted: the one labelled as
  // the microphone, else the first, since the camera's comes after it. More than one
  // labelled so is not Meet's page as measured (a script may have added one): none is used.
  function pickMic(elements) {
    const label = (el) => el.getAttribute("aria-label") || "";
    const labelled = elements.filter((el) => /microphone/i.test(label(el)));
    if (labelled.length > 1) return null;
    return labelled[0] || elements[0] || null;
  }

  // Google Meet, measured in Edge (SPEC, Phase 4). Recognised by its English labels only.
  const meet = {
    id: "meet",
    name: "Google Meet",
    hosts: ["meet.google.com"],
    releasesMic: false,
    readsWhileHidden: false,
    observe: ["data-is-muted", "aria-label"],
    micButton: (doc) => pickMic([...doc.querySelectorAll("button[data-is-muted]")]),
    readMuted: (button) => {
      const value = button?.getAttribute("data-is-muted");
      return value === "true" ? true : value === "false" ? false : null;
    },
    // The pre-join screen has the same microphone button, but no Leave call.
    inCall: (doc, _location, button) => Boolean(button) && [...doc.querySelectorAll("button[aria-label]")]
      .some((el) => /leave call/i.test(el.getAttribute("aria-label"))),
    isMuteKey: (event) => event.metaKey && !event.ctrlKey && !event.altKey && !event.shiftKey
      && event.key.toLowerCase() === "d",
  };

  // Scaler's live classes, measured in Edge on 2026-12-02 (mentor view): the microphone is
  // an icon-only link whose data-cy names what a click does, so it reads the other way
  // round: "meetings-mute-audio-button" while live, "meetings-unmute-audio-button" while
  // muted. Scaler stops capturing while muted. Language-independent.
  const SCALER_MIC = { "meetings-mute-audio-button": false, "meetings-unmute-audio-button": true };
  const scaler = {
    id: "scaler",
    name: "Scaler",
    hosts: ["www.scaler.com"],
    releasesMic: true,
    // Its button is ordinary page markup, changed as the state changes. Not measured in a
    // hidden tab yet; a read is only trusted with no click of ours on its way.
    readsWhileHidden: true,
    observe: ["data-cy"],
    micButton: (doc) => {
      const buttons = [...doc.querySelectorAll('[data-cy="meetings-mute-audio-button"], [data-cy="meetings-unmute-audio-button"]')];
      return buttons.length === 1 ? buttons[0] : null;
    },
    readMuted: (button) => {
      const value = SCALER_MIC[button?.getAttribute("data-cy")];
      return value === undefined ? null : value;
    },
    // A class is /meetings/i/<id>/live with its leave button; the site is a single-page
    // app, so the path is checked each time rather than only when the script loads. The
    // mic button is not required: redrawn for a moment, it is no reason to leave the class.
    inCall: (doc, location) => /^\/meetings\/i\/[^/]+\/live\/?$/.test(location.pathname)
      && Boolean(doc.querySelector('[data-cy="meetings-end-call-button"]')),
    isMuteKey: () => false,
  };

  // Bosscoder Academy's mentor sessions, on 100ms Prebuilt, measured in Edge on 2026-12-08
  // (mentor view, /meeting/<id>/teacher; the student view and the preview screen are not
  // measured). The button has no aria state and hashed classes;
  // its icon's data-testid names the state, and is swapped as it changes. A click takes
  // effect once the SDK confirms: 60 ms as measured, longer when it has to open the microphone
  // first, such as a Bluetooth headset's. The button stays current in a hidden tab.
  // Muting mid-session keeps the microphone open, but a session joined muted does not open
  // it until the first unmute: to macOS that looks like no call at all, so it counts as a
  // site that releases the microphone, and the app holds the call while the tab is in the
  // room. Language-independent.
  const BOSSCODER_MIC = { audio_off_btn: true, audio_on_btn: false };
  const bosscoder = {
    id: "bosscoder",
    name: "Bosscoder Academy",
    hosts: ["video.bosscoderacademy.com"],
    releasesMic: true,
    readsWhileHidden: true,
    currentWhileHidden: true,
    showsWithinMs: 3000,
    observe: ["data-testid"],
    micButton: (doc) => {
      const buttons = [...doc.querySelectorAll('button[data-testid="audio_btn"]')];
      return buttons.length === 1 ? buttons[0] : null;
    },
    readMuted: (button) => {
      const value = BOSSCODER_MIC[button?.querySelector("svg")?.getAttribute("data-testid")];
      return value === undefined ? null : value;
    },
    // A session is /meeting/<id>/<role> with the room's leave button; the preview before
    // joining is not measured, so the leave button is what says the room has been joined.
    inCall: (doc, location, button) => Boolean(button)
      && /^\/meeting\/[^/]+\/[^/]+\/?$/.test(location.pathname)
      && Boolean(doc.querySelector('button[data-testid="leave_room_btn"]')),
    // The site's own shortcut, as its tooltip says: "Turn off audio (⌘ + d)".
    isMuteKey: (event) => event.metaKey && !event.ctrlKey && !event.altKey && !event.shiftKey
      && event.key.toLowerCase() === "d",
  };

  const SITES = [meet, scaler, bosscoder];

  function siteFor(hostname) {
    return SITES.find((site) => site.hosts.includes(hostname)) || null;
  }

  root.SimpleMuteSites = { SITES, siteFor, pickMic };
})(globalThis);
