// A Bosscoder Academy session end to end, against a stand-in page served at
// https://video.bosscoderacademy.com. Joined muted, the site records nothing until the first
// unmute, so the app must hold the call while the tab is in the room: the shortcut then
// unmutes the site. Its button takes effect a moment after a click. Run by the
// SimpleMuteE2E runner's "bosscoder" scenario.
const fs = require("fs"), path = require("path");
const { ok, fail, hook, state, sleep, until, withBrowser } = require("./harness.js");

const fixture = fs.readFileSync(path.join(__dirname, "fixture/bosscoder.html"), "utf8");
const ROOM = "https://video.bosscoderacademy.com/meeting/0123456789abcdef01234567/teacher";
// Past the app's idle grace (5 s), after which a call with nothing recording would end.
const PAST_GRACE_MS = 7000;

const micMuted = (page) => page.getAttribute('button[data-testid="audio_btn"] svg', "data-testid").then((v) => v === "audio_off_btn");
const inSession = async () => (await state()).platform.includes("Bosscoder");
const recording = (on) => async () => (await state()).inputActive === on;
const summary = async () => (await state()).summary;

withBrowser(async (context) => {
  await context.exposeBinding("smmCapture", (_source, on) => console.log(`@capture ${on ? "on" : "off"}`));
  await context.route("https://video.bosscoderacademy.com/**", (route) => route.fulfill({
    contentType: "text/html",
    body: new URL(route.request().url()).pathname.startsWith("/meeting/") ? fixture : "<!doctype html><title>Dashboard</title>",
  }));

  // Another page on the site is not a session.
  const other = await context.newPage();
  await other.goto("https://video.bosscoderacademy.com/dashboard");
  await sleep(2500);
  if (await inSession()) fail("a Bosscoder page outside a room counted as a meeting"); else ok("a Bosscoder page outside a room is not a meeting");
  await other.close();

  // Joined muted: nothing records, yet it is a call.
  const page = await context.newPage();
  await page.goto(`${ROOM}?muted`);
  await page.bringToFront();
  if (!(await until("joining a session muted starts a call", inSession, 10000))) throw new Error("no session");
  await until("the microphone is muted to match", async () => (await state()).muted);
  if (!(await state()).inputActive) ok("nothing records yet"); else fail("joined muted, yet recording");
  await sleep(PAST_GRACE_MS);
  if ((await inSession()) && (await state()).muted) ok("the call and the mute last past the idle grace");
  else fail("the call ended while the session was still on");

  // The first press unmutes the site, which starts recording.
  await hook({ do: "shortcut" });
  await until("the shortcut unmutes Bosscoder", async () => !(await micMuted(page)));
  await until("Bosscoder records", recording(true), 10000);
  await until("the microphone is live", async () => !(await state()).muted);

  // Muted mid-session, the site keeps recording, as measured.
  await hook({ do: "shortcut" });
  await until("the shortcut mutes Bosscoder", () => micMuted(page));
  await until("the microphone is muted", async () => (await state()).muted);
  if ((await state()).inputActive) ok("muted mid-session, it keeps recording"); else fail("muted mid-session, recording stopped");

  // A click on its button, and its own ⌘D, move the microphone.
  await page.click('button[data-testid="audio_btn"]');
  await until("a click on Bosscoder's button unmutes the microphone", async () => !(await state()).muted);
  await page.keyboard.press("Meta+d");
  await until("⌘D in Bosscoder mutes the microphone", async () => (await state()).muted);
  await page.keyboard.press("Meta+d");
  await until("⌘D again unmutes it", async () => !(await state()).muted);
  await page.click('button[data-testid="audio_btn"]');
  await until("a click mutes it again", async () => (await state()).muted);

  // An unmute that takes its time, as when a headset has to be opened, is still the user's.
  await page.evaluate(() => { window.confirmMs = 1600; });
  await page.click('button[data-testid="audio_btn"]');
  await until("a click Bosscoder takes 1.6 s to show unmutes the microphone", async () => !(await state()).muted);
  await sleep(1500);
  if (!(await micMuted(page)) && !(await state()).muted) ok("and is not muted back"); else fail("a slow unmute was muted back");
  await page.evaluate(() => { window.confirmMs = 300; });
  await page.click('button[data-testid="audio_btn"]');
  await until("a click mutes it once more", async () => (await state()).muted);
  await sleep(3000); // past the time a click is given to show

  // A script on the page unmutes Bosscoder: no person did, so it is muted back.
  await page.evaluate(() => document.getElementById("mic").click());
  await sleep(800);
  if (!(await state()).muted) fail("a script's unmute in Bosscoder unmuted the microphone"); else ok("a script's unmute leaves the microphone muted");
  await until("Bosscoder is muted back after a script's unmute", () => micMuted(page), 5000);

  // Leaving while muted ends the call, and the mute with it.
  await page.click("#leave");
  await until("leaving the room is seen", async () => !(await inSession()), 5000);
  if (!(await until("the call ends and its mute is cleared", async () => (await summary()) === "Mic idle", PAST_GRACE_MS + 3000))) {
    console.log(`after leaving: summary=${await summary()}`);
  }
});
