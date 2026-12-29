// A web meeting (lib/sites.js): reads and clicks the site's microphone button for
// SimpleMuteMac. The decisions are in lib/mute-logic.js; this file only reaches into the page.
(() => {
  "use strict";
  const { createController } = globalThis.SimpleMuteWeb;
  const site = globalThis.SimpleMuteSites.siteFor(location.hostname);
  if (!site) return;

  const micButton = () => site.micButton(document);

  // The user acting on the microphone control itself: a completed, real click on the site's
  // microphone button, or its own mute key (⌘D on Meet). Only the browser marks an event
  // trusted; another extension's or the page's own scripts cannot fake one. It remembers
  // what the site showed at that moment, and only authorises the change away from that, by
  // the next change, within a moment.
  const GESTURE_MS = site.showsWithinMs ?? 1000;
  let gesture = null; // { at, from }
  const muted = () => site.readMuted(micButton());
  // The button itself, seen, and under the pointer or (Enter or Space, which give a click
  // with no pointer: `detail` 0) focused: a full-page, transparent or covered look-alike
  // must not turn some other click into one "on the mic".
  const onTheMic = (mic, event) => {
    const r = mic.getBoundingClientRect();
    if (r.width < 16 || r.height < 16 || r.width > 200 || r.height > 200) return false;
    const style = getComputedStyle(mic);
    if (style.visibility !== "visible" || Number(style.opacity) < 0.9) return false;
    if (!event.composedPath().includes(mic)) return false;
    if (event.detail === 0) return document.activeElement === mic;
    const hit = document.elementFromPoint(event.clientX, event.clientY);
    return Boolean(hit && mic.contains(hit));
  };
  // Capture phase on window: seen before the site acts on it, so `muted()` is what it showed.
  window.addEventListener("click", (event) => {
    if (!event.isTrusted) return;
    const mic = micButton();
    if (mic && onTheMic(mic, event)) gesture = { at: performance.now(), from: muted() };
  }, { capture: true, passive: true });
  window.addEventListener("keydown", (event) => {
    if (event.isTrusted && site.isMuteKey(event)) {
      gesture = { at: performance.now(), from: muted() };
    }
  }, { capture: true, passive: true });

  // Another page in the same tab (a single-page site moving to another meeting) is a new
  // meeting: the first look after the move says "not in one", which drops any command for
  // the old one, and the next look joins the new one.
  let path = location.pathname;
  const page = {
    inCall: () => {
      if (location.pathname !== path) {
        path = location.pathname;
        return false;
      }
      return site.inCall(document, location, micButton());
    },
    visible: () => site.currentWhileHidden === true || document.visibilityState === "visible",
    readMuted: muted,
    readHidden: () => (site.readsWhileHidden ? muted() : null),
    takeGesture: (toMuted) => {
      if (gesture === null) return false;
      if (performance.now() - gesture.at > GESTURE_MS) {
        gesture = null;
        return false;
      }
      // The site still shows what it did at the gesture: not painted yet, nothing to use it on.
      if (gesture.from === toMuted) return false;
      // Only the way away from what it showed; a gesture made while the button did not
      // read authorises nothing.
      const ok = gesture.from === !toMuted;
      gesture = null;
      return ok;
    },
    dropGesture: () => {
      gesture = null;
    },
    click: () => {
      const button = micButton();
      if (!button) return false;
      button.click();
      return true;
    },
  };

  let port = null;
  // Every state says which site it is from, and whether the site lets go of the microphone
  // while muted: the app keeps the call going for those.
  const send = (message) => port?.postMessage(
    message.type === "state" ? { ...message, site: site.name, releasesMic: site.releasesMic } : message);
  const controller = createController({
    page, send, setTimer: setTimeout, clearTimer: clearTimeout, verifyMs: site.showsWithinMs });

  function connect() {
    // The extension was reloaded or removed: this copy of the script is orphaned. Chromium
    // does not put the new copy into a tab that was already open, so the tab needs a reload.
    if (!chrome.runtime?.id) return stop();
    port = chrome.runtime.connect({ name: "meeting" });
    port.onMessage.addListener((message) => {
      switch (message?.type) {
        case "setMute": return controller.setMute(message.request, message.serial, message.muted === true);
        case "cancel": return controller.cancel(message.request);
        case "check": return controller.check(message.id);
        case "appGone": return controller.disconnected();
      }
    });
    port.onDisconnect.addListener(() => {
      port = null;
      controller.disconnected();
      setTimeout(() => {
        connect();
        controller.resync();
      }, 1000);
    });
  }

  // These pages change constantly; a burst of changes is looked at once.
  let scheduled = false;
  const schedule = () => {
    if (scheduled) return;
    scheduled = true;
    setTimeout(() => {
      scheduled = false;
      controller.evaluate();
    }, 50);
  };
  // A button current in a hidden tab is looked at as it changes: timers there run up to a
  // second late, and two changes seen as one would leave a click of the user's unused.
  let shown = muted();
  const observer = new MutationObserver(() => {
    if (site.currentWhileHidden && muted() !== shown) {
      shown = muted();
      controller.evaluate();
    }
    schedule();
  });
  observer.observe(document.documentElement, {
    subtree: true, childList: true, attributes: true, attributeFilter: site.observe,
  });
  document.addEventListener("visibilitychange", schedule);
  const interval = setInterval(() => controller.evaluate(), 1000);

  function stop() {
    observer.disconnect();
    document.removeEventListener("visibilitychange", schedule);
    clearInterval(interval);
    controller.disconnected();
  }

  connect();
  controller.evaluate();
})();
