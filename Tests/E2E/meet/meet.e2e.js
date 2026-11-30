// Google Meet end to end: Playwright's Chromium with the SimpleMuteMac extension, a stand-in
// Meet page served at https://meet.google.com, and the running --e2e app (through its relay
// and its test hook). Run by the SimpleMuteE2E runner's "meet" scenario, which holds the
// microphone open meanwhile: Meet is only kept in step during a call.
// Env: E2E_HOOK (socket), E2E_EXT (extension folder), E2E_RELAY (SimpleMuteBridge path).
const { chromium } = require("playwright");
const fs = require("fs"), os = require("os"), path = require("path"), net = require("net");

const EXTENSION_ID = "geghhhjeichbmidiecodcecehlgndcbp";
const fixture = fs.readFileSync(path.join(__dirname, "fixture/meet.html"), "utf8");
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

// A person takes a moment after seeing a change before the next one; acting on a state a
// few milliseconds old tests nothing anyone does.
const HUMAN_MS = 300;
async function until(what, check, ms = 4000) {
  const end = Date.now() + ms;
  for (;;) {
    if (await check()) {
      await new Promise((r) => setTimeout(r, HUMAN_MS));
      return ok(what), true;
    }
    if (Date.now() > end) return fail(what), false;
    await new Promise((r) => setTimeout(r, 100));
  }
}
const micMuted = (page) => page.getAttribute("#mic", "data-is-muted").then((v) => v === "true");
const inMeet = async () => (await state()).platform.includes("Google Meet");

(async () => {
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
    await context.route("https://meet.google.com/**", (r) => r.fulfill({ contentType: "text/html", body: fixture }));
    if (!context.serviceWorkers().length) await context.waitForEvent("serviceworker", { timeout: 10000 });

    // The pre-join screen is not a meeting.
    const lobby = await context.newPage();
    await lobby.goto("https://meet.google.com/abc-defg-hij?lobby");
    await new Promise((r) => setTimeout(r, 2500));
    if (await inMeet()) fail("the pre-join screen counted as a meeting"); else ok("the pre-join screen is not a meeting");
    await lobby.close();

    const page = await context.newPage();
    await page.goto("https://meet.google.com/abc-defg-hij");
    // The extension reports a hidden tab's changes only once it is shown, and headless
    // Chromium does not always make a new tab the visible one.
    await page.bringToFront();
    if ((await page.evaluate(() => document.visibilityState)) !== "visible") fail("the Meet tab is not visible");
    if (!(await until("the app sees the Meet tab in a meeting", inMeet, 10000))) throw new Error("no meeting");

    await hook({ do: "shortcut" });
    await until("the shortcut mutes Meet", () => micMuted(page));
    await hook({ do: "shortcut" });
    await until("the shortcut unmutes Meet", async () => !(await micMuted(page)));

    await page.click("#mic");
    await until("a click on Meet's button mutes the microphone", async () => (await state()).muted);
    await page.click("#mic");
    await until("a click on Meet's button unmutes the microphone", async () => !(await state()).muted);

    await page.keyboard.press("Meta+d");
    await until("⌘D in Meet mutes the microphone", async () => (await state()).muted);
    await page.keyboard.press("Meta+d");
    await until("⌘D in Meet unmutes the microphone", async () => !(await state()).muted);

    // A script on the page unmutes Meet: no person did, so the microphone stays muted
    // and Meet is muted back.
    await hook({ do: "shortcut" });
    await until("muted again", () => micMuted(page));
    await page.evaluate(() => document.getElementById("mic").click());
    await new Promise((r) => setTimeout(r, 500));
    if (!(await state()).muted) fail("a script's unmute in Meet unmuted the microphone"); else ok("a script's unmute leaves the microphone muted");
    await until("Meet is muted back after a script's unmute", () => micMuted(page), 5000);
    await hook({ do: "shortcut" });
    await until("unmuted with the shortcut", async () => !(await micMuted(page)));

    // Muting in Meet straight after a shortcut unmute, while the extension still waits to
    // verify that command: the user's mute must stand.
    await hook({ do: "shortcut" });
    await until("muted for the race", () => micMuted(page));
    await hook({ do: "shortcut" });
    // Not `until`: the click comes the moment Meet shows live, before the extension has
    // looked again and closed its command, as when Meet repaints late. Rare at human speed,
    // which is exactly why it is checked here.
    for (let i = 0; i < 100 && (await micMuted(page)); i++) await new Promise((r) => setTimeout(r, 5));
    await page.click("#mic");
    await new Promise((r) => setTimeout(r, 2500)); // past the extension's verify
    if (await micMuted(page) && (await state()).muted) ok("a mute in Meet right after a shortcut unmute stands");
    else fail("a mute in Meet right after a shortcut unmute was undone");
    await hook({ do: "shortcut" });
    await until("and unmuted again", async () => !(await micMuted(page)));

    // Two Meet tabs: the one that joined last is kept in step.
    const second = await context.newPage();
    await second.goto("https://meet.google.com/klm-nopq-rst");
    await second.bringToFront();
    await new Promise((r) => setTimeout(r, 2000));
    await hook({ do: "shortcut" });
    await until("with two tabs, the newer one follows the shortcut", () => micMuted(second));
    await hook({ do: "shortcut" });
    await until("and unmutes with it", async () => !(await micMuted(second)));
    await second.close();

    await page.bringToFront();
    await page.click("#leave");
    await until("leaving the meeting is seen", async () => !(await inMeet()), 5000);
  } catch (error) {
    fail(String(error.message || error));
  } finally {
    await context.close();
    fs.rmSync(profile, { recursive: true, force: true });
  }
  process.exit(failures ? 1 : 0);
})();
