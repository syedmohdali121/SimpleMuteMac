const problems = {
  appNotRunning: "SimpleMuteMac is not running.",
  notRegistered: "Not set up: open SimpleMuteMac › Settings › Meeting Apps and turn on Web meetings.",
  protocol: "This extension and SimpleMuteMac are different versions: update both.",
};

chrome.runtime.sendMessage({ type: "status" }, (status) => {
  const connection = document.getElementById("connection");
  const meeting = document.getElementById("meeting");
  if (!status) {
    connection.textContent = "Starting…";
    return;
  }
  if (status.connected) {
    connection.className = "ok";
    connection.textContent = `Connected to SimpleMuteMac ${status.app ?? ""}`.trim();
  } else {
    connection.className = "off";
    connection.textContent = problems[status.problem] ?? (status.problem ? `Not connected: ${status.problem}` : "Connecting…");
  }
  const meetings = status.meetings ?? [];
  meeting.textContent = meetings.length === 0
    ? "No meeting open."
    : meetings.map((m) => `${m.site ?? "Google Meet"}: ${m.muted ? "muted" : "live"}${m.confirmed ? "" : " (tab in the background)"}`
        + (m.releasesMic && status.connected && !status.hold ? " (needs SimpleMuteMac 1.1.0 or later)" : "")).join("\n");
});
