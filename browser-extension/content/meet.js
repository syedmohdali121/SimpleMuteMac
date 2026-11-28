// Google Meet: reads and clicks Meet's microphone button for SimpleMuteMac. The decisions are
// in lib/meet-logic.js; this file only reaches into the page.
(() => {
  "use strict";
  const { pickMic, createController } = globalThis.SimpleMuteMeet;

  const micButton = () => pickMic([...document.querySelectorAll("button[data-is-muted]")]);
  const leaveButton = () =>
    [...document.querySelectorAll("button[aria-label]")].find((el) => /leave call/i.test(el.getAttribute("aria-label")));

  const page = {
    // The pre-join screen has the same microphone button, but no Leave call.
    inCall: () => Boolean(leaveButton() && micButton()),
    visible: () => document.visibilityState === "visible",
    readMuted: () => {
      const value = micButton()?.getAttribute("data-is-muted");
      return value === "true" ? true : value === "false" ? false : null;
    },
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
    // The extension was reloaded or removed: this copy of the script is orphaned.
    if (!chrome.runtime?.id) return;
    port = chrome.runtime.connect({ name: "meet" });
    port.onMessage.addListener((message) => {
      switch (message?.type) {
        case "setMute": return controller.setMute(message.serial, message.muted === true);
        case "cancel": return controller.cancel(message.serial);
        case "check": return controller.check(message.id);
        case "resync": return controller.resync();
      }
    });
    port.onDisconnect.addListener(() => {
      port = null;
      setTimeout(() => {
        connect();
        controller.resync();
      }, 1000);
    });
  }
  connect();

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
  new MutationObserver(schedule).observe(document.documentElement, {
    subtree: true, childList: true, attributes: true, attributeFilter: ["data-is-muted", "aria-label"],
  });
  document.addEventListener("visibilitychange", schedule);
  setInterval(() => controller.evaluate(), 1000);
  controller.evaluate();
})();
