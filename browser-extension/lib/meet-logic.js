// What the Meet content script decides, kept free of the DOM so it can be tested with Node.
// Loaded before content/meet.js in the same isolated world, as globalThis.SimpleMuteMeet.
//
// Measured in Edge (SPEC, Phase 4 Meet investigation): Meet's button shows a click within
// about 25 ms while the tab is visible. In a hidden tab a click still takes effect, but Meet
// shows nothing until the tab is visible again, so there the state is assumed: the last one
// read, plus our own clicks, which are the only thing that can change it while hidden.
//
// A click of ours stays accounted for until Meet shows it: a newer command changes the
// target behind it rather than dropping it, and its repaint is never taken for a change
// made in Meet. Every state carries the serial of the last command this tab was given, so
// the app can tell a reading taken before a newer command from one taken after.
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
  // now(): milliseconds, for when the tab joined.
  function createController({ page, send, setTimer, clearTimer, now = Date.now }) {
    let inCall = false;
    let joined = null;
    let assumed = null;
    let confirmed = true;
    let lastSerial = null;
    // { serial, target, clicks, expected, timer }: expected is what Meet will show once
    // every click made so far has landed.
    let command = null;
    let reconcileTimer = null;
    // After giving up, a click of ours may still land; its repaint is not the user's.
    let quietUntil = 0;

    function report(cause) {
      const message = { type: "state", muted: assumed, cause, confirmed, joined };
      if (lastSerial !== null) message.serial = lastSerial;
      send(message);
    }

    function ack(serial, result) {
      send({ type: "ack", serial, result });
    }

    function finish(result) {
      if (!command) return;
      if (command.timer !== null) clearTimer(command.timer);
      ack(command.serial, result);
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
      if (!inCall || !page.visible() || command) return;
      const real = page.readMuted();
      if (real === null) return;
      confirmed = true;
      if (real !== assumed) {
        assumed = real;
        report("first");
      } else {
        report("seen");
      }
    }

    function click() {
      if (!page.click()) return finish("noCall");
      command.clicks += 1;
      command.expected = !command.expected;
      if (command.timer !== null) clearTimer(command.timer);
      command.timer = setTimer(() => {
        if (command) command.timer = null;
        resolve(true);
      }, VERIFY_MS);
    }

    // Moves the command on from what Meet shows. `timedOut`: a click has had its time to
    // show, so one that has not was not taken.
    function resolve(timedOut) {
      if (!command) return;
      if (!page.visible()) {
        if (!timedOut) return;
        // Hidden since the click: it lands, but Meet will not show it until visible.
        assumed = command.expected;
        confirmed = false;
        if (assumed !== command.target) {
          if (!page.click()) return finish("noCall");
          command.expected = !command.expected;
          assumed = command.expected;
        }
        report("command");
        return finish("unconfirmed");
      }
      const real = page.readMuted();
      if (real === null) return;
      if (real === command.expected) {
        // Every click has landed.
        assumed = real;
        confirmed = true;
        if (real === command.target) {
          report("command");
          return finish("shown");
        }
        return click(); // a newer command wants it back
      }
      if (!timedOut) return; // a click is still on its way
      // The last click did not land.
      assumed = real;
      confirmed = true;
      if (real === command.target) {
        report("command");
        return finish("shown");
      }
      if (command.clicks >= MAX_CLICKS) {
        quietUntil = now() + VERIFY_MS * 2;
        return finish("gaveUp");
      }
      command.expected = real;
      click();
    }

    // Called on every change to the page, and on a timer.
    function evaluate() {
      if (!page.inCall()) {
        if (inCall) {
          inCall = false;
          joined = null;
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
        joined = now();
        assumed = real;
        confirmed = visible;
        report("first");
        return;
      }
      if (!visible) {
        stopReconcile();
        // Whatever happens while hidden is only seen once the tab is visible again.
        if (confirmed) {
          confirmed = false;
          report("seen");
        }
        return;
      }
      if (command) return resolve(false);
      if (!confirmed) {
        if (reconcileTimer === null) reconcileTimer = setTimer(reconcile, RECONCILE_MS);
        return;
      }
      const real = page.readMuted();
      if (real === null || real === assumed) return;
      assumed = real;
      report(now() < quietUntil ? "command" : "inApp");
    }

    // Moves Meet to `target`: never a blind toggle. Visible, it reads first and clicks only
    // if Meet shows otherwise, then checks; hidden, it goes by the assumed state.
    function setMute(serial, target) {
      if (!inCall) {
        lastSerial = serial;
        return ack(serial, "noCall");
      }
      if (command) {
        // A click is on its way: it is accounted for when Meet shows it, then moved on to
        // this target if that differs.
        ack(command.serial, "superseded");
        command.serial = serial;
        command.target = target;
        lastSerial = serial;
        return resolve(false);
      }
      if (page.visible() && confirmed) {
        const real = page.readMuted();
        if (real === null) {
          lastSerial = serial;
          return ack(serial, "noCall");
        }
        // A change in Meet not reported yet (the page is looked at every second or on a
        // burst of changes) is reported first, as taken before this command.
        if (real !== assumed) {
          assumed = real;
          report(now() < quietUntil ? "command" : "inApp");
        }
        lastSerial = serial;
        if (real === target) {
          // Nothing to click, but the app hears it under this command.
          report("seen");
          return ack(serial, "shown");
        }
        command = { serial, target, clicks: 0, expected: real, timer: null };
        return click();
      }
      lastSerial = serial;
      if (assumed !== target) {
        if (!page.click()) return ack(serial, "noCall");
        assumed = target;
      }
      confirmed = false;
      report("command");
      ack(serial, "unconfirmed");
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

    // This tab reports itself again as a first reading, after its port reconnected.
    function resync() {
      if (inCall && assumed !== null) report("first");
    }

    // The connection to the app is gone: no command of its may still click, and the next
    // connection numbers its commands afresh.
    function disconnected() {
      drop();
      lastSerial = null;
    }

    return {
      evaluate, setMute, cancel, check, resync, disconnected,
      get state() { return { inCall, joined, assumed, confirmed, command, lastSerial }; },
    };
  }

  root.SimpleMuteMeet = { pickMic, createController, VERIFY_MS, MAX_CLICKS, RECONCILE_MS };
})(globalThis);
