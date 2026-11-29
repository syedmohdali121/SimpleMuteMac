// Google Meet: reads and clicks Meet's microphone button for SimpleMuteMac. The decisions are
// in lib/meet-logic.js; this file only reaches into the page.
(() => {
  "use strict";
  const { pickMic, createController } = globalThis.SimpleMuteMeet;

  const micButton = () => pickMic([...document.querySelectorAll("button[data-is-muted]")]);
  const leaveButton = () =>
    [...document.querySelectorAll("button[aria-label]")].find((el) => /leave call/i.test(el.getAttribute("aria-label")));

  // The last real click, tap or key press in this page. Only the browser can mark an event
  // trusted; another extension's or the page's own scripts cannot fake one.
  const GESTURE_MS = 2000;
  let lastGesture = -Infinity;
  for (const type of ["pointerdown", "click", "keydown"]) {
    window.addEventListener(type, (event) => {
      if (event.isTrusted) lastGesture = performance.now();
    }, { capture: true, passive: true });
  }

  const page = {
    // The pre-join screen has the same microphone button, but no Leave call.
    inCall: () => Boolean(leaveButton() && micButton()),
    visible: () => document.visibilityState === "visible",
    readMuted: () => {
      const value = micButton()?.getAttribute("data-is-muted");
      return value === "true" ? true : value === "false" ? false : null;
    },
    recentGesture: () => performance.now() - lastGesture <= GESTURE_MS,
    click: () => {
      const button = micButton();
      if (!button) return false;
      button.click();
      return true;
    },
  };

  let port = null;
  const send = (message) => port?.postMessage(message);
  const controller = createController({ page, send, setTimer: setTimeout, clearTimer: clearTimeout });

  function connect() {
    // The extension was reloaded or removed: this copy of the script is orphaned. Chromium
    // does not put the new copy into a tab that was already open, so the tab needs a reload.
    if (!chrome.runtime?.id) return stop();
    port = chrome.runtime.connect({ name: "meet" });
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

  // Meet changes its page constantly; a burst of changes is looked at once.
  let scheduled = false;
  const schedule = () => {
    if (scheduled) return;
    scheduled = true;
    setTimeout(() => {
      scheduled = false;
      controller.evaluate();
    }, 50);
  };
  const observer = new MutationObserver(schedule);
  observer.observe(document.documentElement, {
    subtree: true, childList: true, attributes: true, attributeFilter: ["data-is-muted", "aria-label"],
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
