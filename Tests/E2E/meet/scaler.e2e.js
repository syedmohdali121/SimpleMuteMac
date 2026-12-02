// A Scaler class end to end, against a stand-in page served at https://www.scaler.com. Scaler
// stops recording while muted, so here the page asks the runner to record or stop
// (`@capture on|off`), and the app sees the microphone go idle mid-class. The app must keep
// the call going while the tab is in its class: the mute stays, the icon stays, and the
// shortcut still reaches Scaler. Run by the SimpleMuteE2E runner's "scaler" scenario.
const fs = require("fs"), path = require("path");
const { ok, fail, hook, state, sleep, until, withBrowser } = require("./harness.js");

const fixture = fs.readFileSync(path.join(__dirname, "fixture/scaler.html"), "utf8");
const CLASS = "https://www.scaler.com/meetings/i/e2e-class/live";
// Past the app's idle grace (5 s), after which a call with nothing recording would end.
const PAST_GRACE_MS = 7000;

const micMuted = (page) => page.getAttribute("#mic", "data-cy").then((v) => v === "meetings-unmute-audio-button");
const inClass = async () => (await state()).platform.includes("Scaler");
const recording = (on) => async () => (await state()).inputActive === on;
// The menu's first line: "Muted" while a call is going on, muted; "Mic idle" with no call
// and no mute. (`visible` alone says little here: a trigger badge also shows the icon.)
const summary = async () => (await state()).summary;

withBrowser(async (context) => {
  await context.exposeBinding("smmCapture", (_source, on) => console.log(`@capture ${on ? "on" : "off"}`));
  await context.route("https://www.scaler.com/**", (route) => route.fulfill({
    contentType: "text/html",
    body: new URL(route.request().url()).pathname.endsWith("/live") ? fixture : "<!doctype html><title>Dashboard</title>",
  }));

  // Another Scaler page is not a class.
  const dashboard = await context.newPage();
  await dashboard.goto("https://www.scaler.com/academy/mentor-dashboard/todos");
  await sleep(2500);
  if (await inClass()) fail("a Scaler page outside a class counted as a meeting"); else ok("a Scaler page outside a class is not a meeting");
  await dashboard.close();

  // Joined muted: nothing records, yet it is a call.
  const page = await context.newPage();
  await page.goto(`${CLASS}?muted`);
  await page.bringToFront();
  if (!(await until("joining a class muted starts a call", inClass, 10000))) throw new Error("no class");
  await until("the microphone is muted to match", async () => (await state()).muted);
  const s = await state();
  if (s.visible && s.summary === "Muted" && !s.inputActive) ok("the icon shows the call muted, with nothing recording");
  else fail(`joined muted: visible=${s.visible} summary=${s.summary} recording=${s.inputActive}`);
  await sleep(PAST_GRACE_MS);
  if ((await inClass()) && (await state()).muted) ok("the call and the mute last past the idle grace");
  else fail("the call ended while the class was still on");

  await hook({ do: "shortcut" });
  await until("the shortcut unmutes Scaler", async () => !(await micMuted(page)));
  await until("Scaler records again", recording(true), 10000);
  await until("the microphone is live", async () => !(await state()).muted);

  await hook({ do: "shortcut" });
  await until("the shortcut mutes Scaler", () => micMuted(page));
  await until("Scaler stops recording", recording(false), 5000);
  await sleep(PAST_GRACE_MS);
  {
    const held = await state();
    if (held.platform.includes("Scaler") && held.muted && held.visible && held.summary === "Muted") ok("muted mid-class: the call, the mute and the icon stay");
    else fail(`muted mid-class: platform=${held.platform} muted=${held.muted} visible=${held.visible} summary=${held.summary}`);
  }

  await page.click("#mic");
  await until("a click on Scaler's button unmutes the microphone", async () => !(await state()).muted);
  await until("and Scaler records", recording(true), 10000);
  await page.click("#mic");
  await until("a click on Scaler's button mutes the microphone", async () => (await state()).muted);
  await until("and Scaler stops recording", recording(false), 5000);

  // A script on the page unmutes Scaler: no person did, so it is muted back.
  await page.evaluate(() => document.getElementById("mic").click());
  await sleep(500);
  if (!(await state()).muted) fail("a script's unmute in Scaler unmuted the microphone"); else ok("a script's unmute leaves the microphone muted");
  await until("Scaler is muted back after a script's unmute", () => micMuted(page), 5000);
  await until("and stops recording", recording(false), 5000);

  // Leaving while muted ends the call, and the mute with it.
  await page.click("#leave");
  await until("leaving the class is seen", async () => !(await inClass()), 5000);
  if (!(await until("the call ends and its mute is cleared", async () => (await summary()) === "Mic idle", PAST_GRACE_MS + 3000))) {
    console.log(`after leaving: summary=${await summary()}`);
  }

  // Closing the tab while muted ends the call the same way, but not before the idle grace.
  const again = await context.newPage();
  await again.goto(`${CLASS}?muted`);
  await again.bringToFront();
  if (!(await until("joined muted again", async () => (await inClass()) && (await state()).muted, 10000))) return;
  await again.close();
  await sleep(2000);
  {
    const soon = await state();
    if (soon.muted) ok("two seconds after the tab closed, the mute still stands");
    else fail("the mute was cleared the moment the tab closed, before the idle grace");
  }
  await until("closing the tab ends the call and clears its mute", async () => (await summary()) === "Mic idle",
    PAST_GRACE_MS + 3000);
});
