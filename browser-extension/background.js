// The extension's service worker: keeps one native-messaging port open to SimpleMuteMac,
// through the relay the app registers with this browser, and routes messages between it
// and the Meet tabs. An open native port also keeps this worker running.

const HOST = "io.github.syedmohdali121.simplemutemac";
const PROTOCOL = 1;

let port = null;
let retryDelay = 1000;
/// What the popup shows.
const status = { connected: false, app: null, problem: null };
/// Meet tabs' ports, and the last state each reported, by tab id.
const tabs = new Map();

chrome.runtime.onConnect.addListener((tabPort) => {
  const tab = tabPort.sender?.tab?.id;
  if (tabPort.name !== "meet" || tab === undefined) return;
  tabs.set(tab, { port: tabPort, state: null });
  tabPort.onMessage.addListener((message) => {
    const entry = tabs.get(tab);
    if (entry && message?.type === "state") entry.state = { muted: message.muted, confirmed: message.confirmed };
    if (entry && message?.type === "left") entry.state = null;
    post({ ...message, tab });
  });
  tabPort.onDisconnect.addListener(() => {
    tabs.delete(tab);
    post({ type: "bye", tab });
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
  port.onMessage.addListener(onMessage);
  port.onDisconnect.addListener(() => {
    const why = chrome.runtime.lastError?.message;
    // "Specified native messaging host not found." means the app has not registered with
    // this browser: not installed, or Google Meet sync is off.
    if (why) status.problem = /not found/i.test(why) ? "notRegistered" : why;
    status.connected = false;
    port = null;
    scheduleReconnect();
  });
  post({ type: "hello", v: PROTOCOL, ext: chrome.runtime.getManifest().version });
}

function scheduleReconnect() {
  setTimeout(connect, retryDelay);
  retryDelay = Math.min(retryDelay * 2, 30000);
}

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
      status.problem = status.connected ? null : "protocol";
      break;
    case "unavailable":
      status.problem = "appNotRunning";
      break;
    case "setMute":
      toTab(message, { type: "ack", tab: message.tab, serial: message.serial, result: "noCall" });
      break;
    case "cancel":
      toTab(message);
      break;
    case "check":
      toTab(message, { type: "checked", id: message.id, reading: "unknown" });
      break;
    case "resync":
      for (const entry of tabs.values()) entry.port.postMessage(message);
      break;
  }
}

// A Manifest V3 worker only runs when an event wakes it: these wake it when the browser
// starts and when the extension is installed or updated, so it connects without waiting
// for a Meet tab. Whatever woke it, connecting at the top level covers the rest.
chrome.runtime.onStartup.addListener(connect);
chrome.runtime.onInstalled.addListener(connect);
connect();
