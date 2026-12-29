// What the content script decides for a web meeting, kept free of the DOM so it can be
// tested with Node. Loaded before lib/sites.js and content/page.js in the same isolated
// world, as globalThis.SimpleMuteWeb. "Meet" below stands for any site in lib/sites.js:
// the rules were worked out on Google Meet and hold for the others.
//
// Measured in Edge (SPEC, Phase 4 Meet investigation): Meet's button shows a click within
// about 25 ms while the tab is visible. In a hidden tab a click still takes effect, but Meet
// shows nothing until the tab is visible again, so there the state is assumed: the last one
// read, plus our own clicks, which are the only thing that can change it while hidden.
//
// Three rules keep a reading from opening the microphone when the user did not ask:
// - A click of ours is accounted for until Meet shows it, whatever happens to the command
//   that made it: its repaint is filed as a command, never as the user.
// - A change to live counts as the user's only right after a real gesture on Meet's
//   microphone control, made while Meet showed muted: a trusted click on that button or
//   the site's own mute key (⌘D on Meet), which scripts cannot fake (content/page.js).
//   The next change, either way, uses it up. Otherwise a change to live is an observation, which the app answers by muting Meet
//   back to a muted microphone. A change to muted is always followed: muting cannot
//   expose anyone.
// - A click of ours that lands against the newest command is clicked back, not followed.
// - Every state carries the serial of the last command this tab was given, so the app can
//   tell a reading taken before a newer command from one taken after.
(function (root) {
  "use strict";

  const VERIFY_MS = 1500;
  const MAX_CLICKS = 3;
  // Meet repaints a moment after the tab becomes visible; reading sooner sees the old state.
  const RECONCILE_MS = 250;
  // How long an unseen click of ours is still expected to show.
  const OWN_CLICK_MS = 5000;
  // Verification attempts that find no button before the command is given up.
  const MAX_UNREADABLE = 3;

  // page: { inCall(), visible(), readMuted() -> true | false | null, click() -> bool,
  //         readHidden() -> true | false | null (optional): the button read while the tab
  //         is hidden, for a site that keeps it current then; null where it does not,
  //         takeGesture(toMuted) -> bool: whether the user just acted on the microphone
  //         control to move it this way. Used up by the first change away from what
  //         Meet showed then; a read still showing that leaves it, as Meet may not have
  //         painted the user's click yet;
  //         dropGesture(): forgets one still waiting, when a newer request arrives }
  // send(message): to the service worker. setTimer / clearTimer: setTimeout / clearTimeout.
  // now(): milliseconds. verifyMs: how long a click is given to show before it is made again.
  function createController({ page, send, setTimer, clearTimer, now = Date.now, verifyMs = VERIFY_MS }) {
    let inCall = false;
    let joined = null;
    let assumed = null;
    let confirmed = true;
    let lastSerial = null;
    // { request, serial, target, clicks, expected, timer, unreadable }: `expected` is what
    // Meet will show once every click made so far has landed.
    let command = null;
    // A command that arrived while the tab had just become visible, waiting for a fresh read.
    let queued = null;
    // What Meet will show once our clicks have all landed, and until when that is expected.
    let ours = null;
    // The newest command's target: what Meet should show, and its request. Cleared once the
    // app takes it back, so no late click of ours is clicked back toward it.
    let lastTarget = null;
    let lastRequest = null;
    let reconcileTimer = null;

    function report(cause) {
      const message = { type: "state", muted: assumed, cause, confirmed, joined };
      if (lastSerial !== null) message.serial = lastSerial;
      send(message);
    }

    function ack(request, result) {
      send({ type: "ack", request, result });
    }

    function finish(result) {
      if (!command) return;
      if (command.timer !== null) clearTimer(command.timer);
      // A correction of our own (request null) answers nobody.
      if (command.request !== null) ack(command.request, result);
      command = null;
    }

    function drop() {
      if (command && command.timer !== null) clearTimer(command.timer);
      command = null;
      queued = null;
    }

    // Meet shows a change read back after a command or a fresh read: whatever caused it,
    // it uses up the user's gesture, which only ever authorises the next change.
    function see(real) {
      if (real !== assumed) page.takeGesture(real);
      assumed = real;
    }

    function stopReconcile() {
      if (reconcileTimer !== null) clearTimer(reconcileTimer);
      reconcileTimer = null;
    }

    // A change Meet shows that no command is waiting for: the user's, if it follows their
    // real gesture toward it; else ours, if it is what our clicks were to show (clicked
    // back if the newest command wants otherwise); else the user's if it is a mute, else
    // something the app should only observe.
    // `correctLate`: a late click of ours is clicked back toward the newest command. Not
    // when a newer request is arriving: it decides where Meet goes, not the old target.
    function causeOf(real, correctLate = true) {
      if (page.takeGesture(real)) {
        ours = null;
        return "inApp";
      }
      if (ours && now() <= ours.until && real === ours.expected) {
        ours = null;
        if (correctLate) correct(real);
        return "command";
      }
      ours = null;
      return real ? "inApp" : "first";
    }

    // A late click of ours put Meet where the newest command did not ask: back it goes.
    function correct(real) {
      if (command || queued || lastTarget === null || real === lastTarget) return;
      command = { request: null, serial: lastSerial, target: lastTarget, clicks: 0, expected: real, timer: null, unreadable: 0 };
      click();
    }

    function reconcile() {
      reconcileTimer = null;
      if (!inCall || !page.visible() || command) return;
      const real = page.readMuted();
      if (real === null) return;
      confirmed = true;
      // A click of ours still on its way stays ours: only seeing it land retires it.
      const landed = ours !== null && now() <= ours.until && real === ours.expected;
      if (landed || (ours && now() > ours.until)) ours = null;
      if (real !== assumed) {
        see(real);
        report(landed ? "command" : "first");
        if (landed) correct(real);
      } else {
        report("seen");
      }
      if (queued) {
        const { request, serial, target } = queued;
        queued = null;
        setMute(request, serial, target);
      }
    }

    // The button read while hidden, on a site that keeps it current then (else null). A
    // click of ours it shows has landed, and stops being expected: otherwise it would keep
    // later readings from counting for the rest of OWN_CLICK_MS.
    function readHidden() {
      const fresh = page.readHidden ? page.readHidden() : null;
      if (fresh !== null && ours && now() <= ours.until && fresh === ours.expected) ours = null;
      return fresh;
    }

    function armVerify() {
      if (command.timer !== null) clearTimer(command.timer);
      command.timer = setTimer(() => {
        if (command) command.timer = null;
        resolve(true);
      }, verifyMs);
    }

    function click() {
      if (!page.click()) return finish("noCall");
      command.clicks += 1;
      command.expected = !command.expected;
      ours = { expected: command.expected, until: now() + OWN_CLICK_MS };
      armVerify();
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
          ours = { expected: command.expected, until: now() + OWN_CLICK_MS };
          assumed = command.expected;
        }
        report("command");
        return finish("unconfirmed");
      }
      const real = page.readMuted();
      if (real === null) {
        if (!timedOut) return;
        command.unreadable += 1;
        if (command.unreadable >= MAX_UNREADABLE) return finish("noCall");
        return armVerify();
      }
      // The user's real gesture on the microphone, toward what Meet now shows: theirs, even
      // when it matches what our clicks were to show. The command gives way, or its verify
      // would click the user back. Asked on the verify too: the click can land just as it
      // fires.
      if (page.takeGesture(real)) return userTookOver(real);
      if (real === command.expected) {
        // Every click has landed.
        ours = null;
        see(real);
        confirmed = true;
        if (real === command.target) {
          report("command");
          return finish("shown");
        }
        return click(); // a newer command wants it back
      }
      if (!timedOut) return; // a click is still on its way
      // The last click did not land; a late repaint of it is still ours (see `ours`).
      see(real);
      confirmed = true;
      if (real === command.target) {
        report("command");
        return finish("shown");
      }
      if (command.clicks >= MAX_CLICKS) return finish("gaveUp");
      command.expected = real;
      click();
    }

    // The user acted in Meet while a command was on its way: theirs is followed, and any
    // click of ours still to show is clicked back toward it rather than toward the app's.
    function userTookOver(real) {
      const request = command.request;
      if (command.timer !== null) clearTimer(command.timer);
      command = null;
      // The gesture proves our click had shown: nothing of ours is still on its way, and a
      // later change (a host's mute) must not be taken for it and clicked back.
      ours = null;
      confirmed = true;
      lastTarget = real;
      // The gesture was made while Meet showed the other state, so our click had shown it,
      // even if it was never looked at: said first, or the user's change says nothing new.
      if (assumed !== !real) {
        assumed = !real;
        report("command");
      }
      assumed = real;
      report("inApp");
      if (request !== null) ack(request, "unconfirmed");
    }

    // Called on every change to the page, and on a timer.
    function evaluate() {
      if (!page.inCall()) {
        if (inCall) {
          inCall = false;
          joined = null;
          lastTarget = null;
          drop();
          stopReconcile();
          assumed = null;
          confirmed = true;
          ours = null;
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
        see(real);
        confirmed = visible;
        report("first");
        return;
      }
      if (!visible) {
        stopReconcile();
        readHidden();
        // Whatever happens while hidden is only seen once the tab is visible again.
        if (confirmed) {
          confirmed = false;
          report("seen");
        }
        if (queued) {
          const { request, serial, target } = queued;
          queued = null;
          setMute(request, serial, target);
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
      report(causeOf(real));
    }

    // Moves Meet to `target`: never a blind toggle. Visible, it reads first and clicks only
    // if Meet shows otherwise, then checks; hidden, it goes by the assumed state. `request`
    // names this request in its acknowledgement; `serial` is the app's command it carries.
    function setMute(request, serial, target) {
      // The newest command is the only one wanted: one still waiting is dropped.
      if (queued) {
        ack(queued.request, "superseded");
        queued = null;
      }
      // What Meet shows already belongs to the request before this one: said under that
      // one. A gesture still waiting for Meet to paint it is then forgotten: this request
      // came after it, and the newest intent wins.
      if (inCall && confirmed && page.visible()) {
        const real = page.readMuted();
        if (real !== null && command) {
          if (page.takeGesture(real)) userTookOver(real);
        } else if (real !== null && real !== assumed) {
          assumed = real;
          report(causeOf(real, false));
        }
      }
      page.dropGesture();
      lastTarget = target;
      lastRequest = request;
      if (!inCall) {
        lastSerial = serial;
        return ack(request, "noCall");
      }
      if (command) {
        // A click is on its way: it is accounted for when Meet shows it, then moved on to
        // this target if that differs.
        if (command.request !== null) ack(command.request, "superseded");
        command.request = request;
        command.serial = serial;
        command.target = target;
        lastSerial = serial;
        return resolve(false);
      }
      const visible = page.visible();
      if (visible && !confirmed) {
        // Just visible again: Meet has not repainted yet, so this waits for a fresh read.
        // Its serial is taken when it is applied: the read before that is not its result.
        queued = { request, serial, target };
        if (reconcileTimer === null) reconcileTimer = setTimer(reconcile, RECONCILE_MS);
        return;
      }
      if (visible) {
        const real = page.readMuted();
        if (real === null) {
          lastSerial = serial;
          return ack(request, "noCall");
        }
        // A change in Meet not reported yet (the page is looked at every second or on a
        // burst of changes) is reported first, as taken before this command.
        if (real !== assumed) {
          assumed = real;
          report(causeOf(real, false));
        }
        lastSerial = serial;
        if (command) {
          // That change was a late click of ours, and its correction is already clicking
          // toward this target: it becomes this request's.
          command.request = request;
          command.serial = serial;
          return;
        }
        if (real === target) {
          // Nothing to click, but the app hears it under this command.
          report("seen");
          return ack(request, "shown");
        }
        command = { request, serial, target, clicks: 0, expected: real, timer: null, unreadable: 0 };
        return click();
      }
      // A site that keeps its button current while hidden is read rather than assumed: the
      // user or the site may have changed it since. Not while a click of ours may still be
      // on its way, which a stale page would not show yet.
      const fresh = readHidden();
      if (fresh !== null && fresh !== assumed && !(ours && now() <= ours.until)) {
        assumed = fresh;
        report(causeOf(fresh, false));
      }
      lastSerial = serial;
      if (assumed !== target) {
        if (!page.click()) return ack(request, "noCall");
        assumed = target;
        ours = { expected: target, until: now() + OWN_CLICK_MS };
      }
      confirmed = false;
      report("command");
      ack(request, "unconfirmed");
    }

    function cancel(request) {
      if (command && command.request === request) {
        if (command.timer !== null) clearTimer(command.timer);
        command = null;
      }
      if (request === lastRequest) {
        // The app no longer wants this tab anywhere: no correction toward it either. Clicks
        // already made stay ours (`ours`) when they show.
        lastTarget = null;
        if (command && command.request === null) {
          if (command.timer !== null) clearTimer(command.timer);
          command = null;
        }
      }
      if (queued && queued.request === request) {
        // The app counts it as sent: readings from now on are filed under it.
        lastSerial = queued.serial;
        queued = null;
      }
    }

    // What Meet shows, for a question the app is deciding. Only what was read counts.
    function check(id) {
      let reading = "unknown";
      if (command || queued) reading = "pressing";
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
      lastTarget = null;
      lastRequest = null;
    }

    return {
      evaluate, setMute, cancel, check, resync, disconnected,
      get state() { return { inCall, joined, assumed, confirmed, command, queued, lastSerial }; },
    };
  }

  root.SimpleMuteWeb = { createController, VERIFY_MS, MAX_CLICKS, RECONCILE_MS, OWN_CLICK_MS };
})(globalThis);
