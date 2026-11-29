// What the Meet content script decides, kept free of the DOM so it can be tested with Node.
// Loaded before content/meet.js in the same isolated world, as globalThis.SimpleMuteMeet.
//
// Measured in Edge (SPEC, Phase 4 Meet investigation): Meet's button shows a click within
// about 25 ms while the tab is visible. In a hidden tab a click still takes effect, but Meet
// shows nothing until the tab is visible again, so there the state is assumed: the last one
// read, plus our own clicks, which are the only thing that can change it while hidden.
(function (root) {
  "use strict";

  const VERIFY_MS = 1500;
  const MAX_CLICKS = 3;
  // Meet repaints a moment after the tab becomes visible; reading sooner sees the old state.
  const RECONCILE_MS = 250;

  // Meet's microphone control among the elements carrying data-is-muted: the one labelled as
  // the microphone, else the first, since the camera's comes after it.
  function pickMic(elements) {
    const label = (el) => el.getAttribute("aria-label") || "";
    return elements.find((el) => /microphone/i.test(label(el))) || elements[0] || null;
  }

  // page: { inCall(), visible(), readMuted() -> true | false | null, click() -> bool }
  // send(message): to the service worker. setTimer / clearTimer: setTimeout / clearTimeout.
  function createController({ page, send, setTimer, clearTimer }) {
    let inCall = false;
    let assumed = null;
    let confirmed = true;
    let command = null;
    let reconcileTimer = null;

    const report = (cause, extra) => send({ type: "state", muted: assumed, cause, confirmed, ...extra });

    function finish(result) {
      if (!command) return;
      if (command.timer !== null) clearTimer(command.timer);
      send({ type: "ack", serial: command.serial, result });
      command = null;
    }

    function drop() {
      if (command && command.timer !== null) clearTimer(command.timer);
      command = null;
    }

    function stopReconcile() {
      if (reconcileTimer !== null) clearTimer(reconcileTimer);
      reconcileTimer = null;
    }

    function reconcile() {
      reconcileTimer = null;
      if (!inCall || !page.visible()) return;
      const real = page.readMuted();
      if (real === null) return;
      confirmed = true;
      if (real !== assumed) {
        assumed = real;
        report("first");
      }
    }

    // Called on every change to the page, and on a timer.
    function evaluate() {
      if (!page.inCall()) {
        if (inCall) {
          inCall = false;
          drop();
          stopReconcile();
          assumed = null;
          confirmed = true;
          send({ type: "left" });
        }
        return;
      }
      const visible = page.visible();
      if (!inCall) {
        const real = page.readMuted();
        if (real === null) return;
        inCall = true;
        assumed = real;
        confirmed = visible;
        report("first");
        return;
      }
      if (!visible) return stopReconcile();
      if (!confirmed) {
        if (reconcileTimer === null) reconcileTimer = setTimer(reconcile, RECONCILE_MS);
        return;
      }
      const real = page.readMuted();
      if (real === null || real === assumed) return;
      assumed = real;
      if (command && real === command.target) {
        const serial = command.serial;
        finish("shown");
        report("command", { serial });
      } else {
        report("inApp");
      }
    }

    function clickAndVerify() {
      if (!page.click()) return finish("noCall");
      command.clicks += 1;
      command.timer = setTimer(verify, VERIFY_MS);
    }

    function verify() {
      if (!command) return;
      command.timer = null;
      const serial = command.serial;
      if (!page.visible()) {
        // Hidden since the click: it took, but Meet will not show it until visible again.
        assumed = command.target;
        confirmed = false;
        finish("unconfirmed");
        return report("command", { serial });
      }
      const real = page.readMuted();
      if (real === command.target) {
        assumed = real;
        finish("shown");
        return report("command", { serial });
      }
      if (command.clicks >= MAX_CLICKS) return finish("gaveUp");
      clickAndVerify();
    }

    // Moves Meet to `target`: never a blind toggle. Visible, it reads first and clicks only
    // if Meet shows otherwise, then checks; hidden, it goes by the assumed state.
    function setMute(serial, target) {
      drop();
      if (!inCall) return send({ type: "ack", serial, result: "noCall" });
      if (page.visible() && confirmed) {
        const real = page.readMuted();
        if (real === null) return send({ type: "ack", serial, result: "noCall" });
        // A change in Meet not reported yet (the page is looked at every second or on a
        // burst of changes) is reported before the command, or the app never hears of it.
        if (real !== assumed) {
          assumed = real;
          report("inApp");
        }
        if (real === target) return send({ type: "ack", serial, result: "shown" });
        command = { serial, target, clicks: 0, timer: null };
        return clickAndVerify();
      }
      if (assumed === target) return send({ type: "ack", serial, result: "unconfirmed" });
      if (!page.click()) return send({ type: "ack", serial, result: "noCall" });
      assumed = target;
      confirmed = false;
      report("command", { serial });
      send({ type: "ack", serial, result: "unconfirmed" });
    }

    function cancel(serial) {
      if (command && command.serial === serial) drop();
    }

    // What Meet shows, for a question the app is deciding. Only what was read counts.
    function check(id) {
      let reading = "unknown";
      if (command) reading = "pressing";
      else if (inCall && confirmed && page.visible()) {
        const real = page.readMuted();
        if (real !== null) reading = real ? "muted" : "live";
      }
      send({ type: "checked", id, reading });
    }

    // The app (re)connected: it hears this tab's state as a first reading.
    function resync() {
      if (inCall && assumed !== null) report("first");
    }

    return { evaluate, setMute, cancel, check, resync, get state() { return { inCall, assumed, confirmed, command } } };
  }

  root.SimpleMuteMeet = { pickMic, createController, VERIFY_MS, MAX_CLICKS, RECONCILE_MS };
})(globalThis);
