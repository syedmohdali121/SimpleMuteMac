// The extension's service worker: keeps one native-messaging port open to SimpleMuteMac,
// through the relay the app registers with this browser, and routes messages between it
// and the meeting tabs (Google Meet, Scaler, …: lib/sites.js). An open native port also
// keeps this worker running.

const HOST = "io.github.syedmohdali121.simplemutemac";
const PROTOCOL = 2;
const RETRY_ALARM = "reconnect";

let port = null;
// From connecting until the snapshot has gone: tab updates only refresh the cache, so the
// app sees every tab at once before any single one.
let handshaking = false;
let retryDelay = 1000;
/// What the popup shows. `hold`: the app keeps a call going while a tab on a site that lets
/// go of the microphone is in its meeting (1.1.0). An older app would end that call and
/// clear its mute mid-meeting, so those tabs are kept from it.
const status = { connected: false, app: null, problem: null, hold: false };
const forApp = (entry) => status.hold || !entry.releasesMic;
/// Meeting tabs' ports, and the last state each reported, by tab id.
const tabs = new Map();

chrome.runtime.onConnect.addListener((tabPort) => {
  const tab = tabPort.sender?.tab?.id;
  if (tabPort.name !== "meeting" || tab === undefined) return;
  tabs.set(tab, { port: tabPort, state: null });
  tabPort.onMessage.addListener((message) => {
    const entry = tabs.get(tab);
    if (entry && message?.type === "state") {
      entry.releasesMic = message.releasesMic === true;
      entry.state = {
        muted: message.muted, confirmed: message.confirmed, joined: message.joined, serial: message.serial,
        site: message.site, releasesMic: message.releasesMic,
      };
    }
    if (entry && message?.type === "left") entry.state = null;
    if (!handshaking && entry && forApp(entry)) post({ ...message, tab });
  });
  tabPort.onDisconnect.addListener(() => {
    const entry = tabs.get(tab);
    tabs.delete(tab);
    if (!handshaking && entry && forApp(entry)) post({ type: "bye", tab });
  });
});

chrome.runtime.onMessage.addListener((message, _sender, reply) => {
  if (message?.type !== "status") return false;
  const meetings = [...tabs.entries()].filter(([, entry]) => entry.state).map(([tab, entry]) => ({ tab, ...entry.state }));
  reply({ ...status, meetings });
  return false;
});

function connect() {
  if (port) return;
  try {
    port = chrome.runtime.connectNative(HOST);
  } catch (error) {
    status.problem = String(error);
    return scheduleReconnect();
  }
  handshaking = true;
  port.onMessage.addListener(onMessage);
  port.onDisconnect.addListener(() => {
    const why = chrome.runtime.lastError?.message;
    // "Specified native messaging host not found." means the app has not registered with
    // this browser: not installed, or Web meetings sync is off. The relay saying the app is
    // not running is followed by its exit, which is no news.
    if (why && !(status.problem === "appNotRunning" && /exited/i.test(why))) {
      status.problem = /not found/i.test(why) ? "notRegistered" : why;
    }
    status.connected = false;
    port = null;
    // No command of a connection that is gone may still click.
    for (const entry of tabs.values()) entry.port.postMessage({ type: "appGone" });
    scheduleReconnect();
  });
  const manifest = chrome.runtime.getManifest();
  post({ type: "hello", v: PROTOCOL, ext: manifest.version_name ?? manifest.version });
}

// A timer for quick retries while this worker is awake, and an alarm, which wakes it, for
// when it has gone idle without a port: starting the app later still reconnects.
function scheduleReconnect() {
  setTimeout(connect, retryDelay);
  retryDelay = Math.min(retryDelay * 2, 30000);
  chrome.alarms.create(RETRY_ALARM, { periodInMinutes: 0.5 });
}

chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === RETRY_ALARM) connect();
});

function post(message) {
  if (port) port.postMessage(message);
}

function toTab(message, fallback) {
  const entry = tabs.get(message.tab);
  if (entry) entry.port.postMessage(message);
  else if (fallback) post(fallback);
}

function onMessage(message) {
  switch (message?.type) {
    case "hello":
      retryDelay = 1000;
      status.connected = message.v === PROTOCOL;
      status.app = message.app ?? null;
      status.hold = message.hold === true;
      status.problem = status.connected ? null : "protocol";
      if (!status.connected) break;
      chrome.alarms.clear(RETRY_ALARM);
      // Every tab in a meeting at once, with when each joined, so the app picks the one to
      // keep in step before acting on any of them.
      post({
        type: "snapshot",
        tabs: [...tabs.entries()].filter(([, entry]) => entry.state && forApp(entry))
          .map(([tab, entry]) => ({ tab, ...entry.state })),
      });
      handshaking = false;
      break;
    case "unavailable":
      status.problem = "appNotRunning";
      break;
    case "setMute":
      toTab(message, { type: "ack", tab: message.tab, request: message.request, result: "noCall" });
      break;
    case "cancel":
      toTab(message);
      break;
    case "check":
      toTab(message, { type: "checked", tab: message.tab, id: message.id, reading: "unknown" });
      break;
  }
}

// A Manifest V3 worker only runs when an event wakes it: these wake it when the browser
// starts and when the extension is installed or updated, so it connects without waiting
// for a meeting tab. Whatever woke it, connecting at the top level covers the rest.
chrome.runtime.onStartup.addListener(connect);
chrome.runtime.onInstalled.addListener(connect);
connect();
