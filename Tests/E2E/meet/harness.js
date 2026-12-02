// What the Playwright scripts share: the app's test hook, waiting the way a person would,
// and a Chromium profile with the SimpleMuteMac extension and its relay registered.
// Env: E2E_HOOK (socket), E2E_EXT (extension folder), E2E_RELAY (SimpleMuteBridge path).
const { chromium } = require("playwright");
const fs = require("fs"), os = require("os"), path = require("path"), net = require("net");

const EXTENSION_ID = "geghhhjeichbmidiecodcecehlgndcbp";
let failures = 0;
const ok = (what) => console.log(`✔ ${what}`);
const fail = (what) => { failures += 1; console.log(`✖ ${what}`); };

function hook(command) {
  return new Promise((resolve, reject) => {
    const socket = net.createConnection(process.env.E2E_HOOK);
    let data = "";
    socket.on("connect", () => socket.write(JSON.stringify(command) + "\n"));
    socket.on("data", (chunk) => { data += chunk; if (data.includes("\n")) { socket.end(); resolve(JSON.parse(data)); } });
    socket.on("error", reject);
  });
}
const state = () => hook({ do: "state" });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// A person takes a moment after seeing a change before the next one; acting on a state a
// few milliseconds old tests nothing anyone does.
const HUMAN_MS = 300;
async function until(what, check, ms = 4000) {
  const end = Date.now() + ms;
  for (;;) {
    if (await check()) {
      await sleep(HUMAN_MS);
      return ok(what), true;
    }
    if (Date.now() > end) return fail(what), false;
    await sleep(100);
  }
}

// Runs `body(context)` in a fresh headless Chromium with the extension loaded, then exits
// with the result.
async function withBrowser(body) {
  const profile = fs.mkdtempSync(path.join(os.tmpdir(), "simplemute-e2e-chromium-"));
  fs.mkdirSync(path.join(profile, "NativeMessagingHosts"));
  fs.writeFileSync(path.join(profile, "NativeMessagingHosts", "io.github.syedmohdali121.simplemutemac.json"), JSON.stringify({
    name: "io.github.syedmohdali121.simplemutemac", description: "SimpleMuteMac browser bridge (e2e)",
    path: process.env.E2E_RELAY, type: "stdio", allowed_origins: [`chrome-extension://${EXTENSION_ID}/`],
  }));
  const ext = process.env.E2E_EXT;
  const context = await chromium.launchPersistentContext(profile, {
    channel: "chromium", headless: true,
    // Headless Chromium on macOS can mark the tab hidden (occlusion), and the extension
    // rightly waits for a hidden tab to be shown before trusting what it reads.
    args: [`--disable-extensions-except=${ext}`, `--load-extension=${ext}`,
           "--disable-backgrounding-occluded-windows", "--disable-renderer-backgrounding",
           "--disable-background-timer-throttling"],
  });
  try {
    if (!context.serviceWorkers().length) await context.waitForEvent("serviceworker", { timeout: 10000 });
    await body(context);
  } catch (error) {
    fail(String(error.message || error));
  } finally {
    await context.close();
    fs.rmSync(profile, { recursive: true, force: true });
  }
  process.exit(failures ? 1 : 0);
}

module.exports = { ok, fail, hook, state, sleep, until, withBrowser };
