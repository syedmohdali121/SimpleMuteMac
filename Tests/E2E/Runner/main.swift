import Foundation

// SimpleMuteE2E [--quick] [--real] [--keep-app] [--list] [scenario ...]
// Drives a running (or freshly launched) --e2e build of SimpleMuteMac and checks what it
// does from outside: the device's mute, the audio that arrives, the app's own state.
let args = Array(CommandLine.arguments.dropFirst())
let quick = args.contains("--quick")
let real = args.contains("--real")
let keepApp = args.contains("--keep-app")
// Scenario names: every word that is not an option, nor the path given to --app.
let names = args.enumerated().filter { index, arg in
    !arg.hasPrefix("--") && (index == 0 || args[index - 1] != "--app")
}.map(\.element)

// Run by ./e2e.sh before it quits SimpleMuteMac: quitting unmutes, so never mid-call.
if args.contains("--preflight") {
    // Not knowing is not idle: an unreadable list or device refuses as surely as a busy one.
    guard let devices = InputDevice.checkedAll(), !devices.isEmpty else {
        print("✖ the input devices cannot be read: whether a call is going on is unknown. Run ./e2e.sh --force to go ahead.")
        exit(3)
    }
    let busy = devices.filter { $0.running != false }
    guard busy.isEmpty else {
        print("✖ \(busy.map(\.name).joined(separator: ", ")) in use: a call may be going on, and the tests would quit")
        print("  SimpleMuteMac, which unmutes. End it, or run ./e2e.sh --force.")
        exit(3)
    }
    exit(0)
}

if args.contains("--list") {
    for s in Scenarios.all { print("\(s.name.padding(toLength: 16, withPad: " ", startingAt: 0)) \(s.summary)") }
    exit(0)
}
if args.contains("--affected") { Affected.report(); exit(0) }
if let i = args.firstIndex(of: "--app"), i + 1 < args.count { AppProcess.bundle = args[i + 1] }
AppProcess.standIns = !real

let unknown = names.filter { n in !Scenarios.all.contains { $0.name == n } }
guard unknown.isEmpty else { print("unknown scenario(s): \(unknown.joined(separator: ", ")); see --list"); exit(2) }
var chosen = names.isEmpty ? Scenarios.all : Scenarios.all.filter { names.contains($0.name) }
let selected = chosen.map(\.name)
// Both need a Teams meeting: the race runs in the one `teams` starts.
let shareTeams = chosen.contains { $0.name == "teams" } && chosen.contains { $0.name == "teams-race" }
if shareTeams { chosen.removeAll { $0.name == "teams-race" } }

setvbuf(stdout, nil, _IOLBF, 0)
var report = ["SimpleMuteMac e2e \(ISO8601DateFormatter().string(from: Date()))\(quick ? " (quick)" : "")\(real ? " (real Teams and Zoom)" : "")"]
func say(_ line: String) { print(line); report.append(line) }

/// Keeps dist/e2e/failed.txt (failed-real.txt with --real, which a pass against a stand-in must
/// not clear), for `./e2e.sh --failed`: what failed or was never reached goes
/// on it, and comes off only by passing. A skip leaves it as it was.
func saveFailed(adding: Set<String>, passed: Set<String>) {
    let file = URL(fileURLWithPath: real ? "dist/e2e/failed-real.txt" : "dist/e2e/failed.txt")
    let earlier = Set(((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init))
    let names = Scenarios.all.map(\.name).filter(earlier.subtracting(passed).union(adding).contains)
    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? names.map { $0 + "\n" }.joined().write(to: file, atomically: true, encoding: .utf8)
}

do {
    if AppProcess.running() == nil { _ = try AppProcess.launch() }
} catch {
    saveFailed(adding: Set(selected), passed: [])
    print("✖ \(error)"); exit(2)
}
let originalInput = InputDevice.defaultInput
var passed = 0, failed = 0, skipped = 0, knownIssues = 0
/// Reached, whatever came of it; and of those, what `./e2e.sh --failed` is to run or forget.
var reached = Set<String>(), toRerun = Set<String>(), toForget = Set<String>()
func count(_ name: String, _ status: String) {
    reached.insert(name)
    switch status {
    case "✖": failed += 1; toRerun.insert(name)
    case "–": skipped += 1
    case "!": knownIssues += 1; toForget.insert(name)
    default: passed += 1; toForget.insert(name)
    }
}
/// Inputs some process is recording from now; nil when they cannot be read.
func busyInputs() -> Set<String>? { InputDevice.recording() }

/// The inputs still recording at the end of a scenario that were not when it began, polled
/// for 10 s. nil: no reading succeeded, so whether it left one is unknown.
func leftInUse(since before: Set<String>) -> Set<String>? {
    var left: Set<String>?
    _ = waitFor(10) {
        guard let now = busyInputs() else { return false }
        left = now.subtracting(before)
        return left!.isEmpty
    }
    return left
}

var stoppedBy: String?
for (index, scenario) in chosen.enumerated() {
    let context = Context(quick: quick, real: real)
    context.sharesMeeting = shareTeams && scenario.name == "teams"
    context.reset()
    // What was already in use is not this scenario's doing.
    let busyBefore = busyInputs()
    let mark = AppProcess.logMark()
    let started = Date()
    // Decided once, after the scenario, its cleanup and the check below.
    var skippedBecause: Skip?
    var known: KnownIssue?
    do {
        try scenario.run(context)
    } catch let issue as KnownIssue {
        known = issue
        context.note((issue.reproduced ? "known issue, still there: " : "no longer reproduces: ") + issue.what)
    } catch let skip as Skip {
        skippedBecause = skip
        context.note("skipped: \(skip.reason)")
    } catch {
        context.expect(false, "\(error)")
    }
    context.reset()
    if !chosen[(index + 1)...].contains(where: { Affected.pressed.contains($0.name) }) { AXApp.quitAll(context) }
    // A scenario that leaves a microphone open (a meeting app still in its meeting) fails
    // here, and the run stops: every scenario after it would fail for the same reason.
    if let before = busyBefore {
        switch leftInUse(since: before) {
        case let left? where !left.isEmpty:
            let names = (InputDevice.checkedAll() ?? []).filter { left.contains($0.uid) }.map(\.name)
            context.expect(false, "left \(names.joined(separator: ", ")) in use")
            stoppedBy = "\(scenario.name) left \(names.joined(separator: ", ")) in use"
        case nil:
            context.note("the inputs could not be read, so whether this left one in use is unknown")
        default: break
        }
    } else {
        context.note("the inputs could not be read, so whether this left one in use is unknown")
    }
    // A failure, even one recorded before a skip, outranks everything; then a skip, then a
    // known issue that still reproduces.
    let status: String
    if !context.failures.isEmpty { status = "✖" }
    else if skippedBecause != nil { status = "–" }
    else if known?.reproduced == true { status = "!" }
    else { status = "✔" }
    count(scenario.name, status)
    if !context.latencies.isEmpty {
        context.note("sound stopped " + context.latencies.map { String(format: "%.0f", $0 * 1000) }.joined(separator: ", ") + " ms after each mute")
    }
    say(String(format: "%@ %@ (%.1f s) — %@", status, scenario.name, Date().timeIntervalSince(started), scenario.summary))
    for note in context.notes { say("    · \(note)") }
    for failure in context.failures { say("    ✖ \(failure)") }
    var raceStatus: String?
    if context.sharesMeeting {
        let race = Scenarios.all.first { $0.name == "teams-race" }!
        let part = context.part
        let mark: String
        var notes = part?.notes ?? []
        if part?.failures.isEmpty == false { mark = "✖" }
        else if let issue = part?.issue {
            mark = issue.reproduced ? "!" : "✔"
            notes.append((issue.reproduced ? "known issue, still there: " : "no longer reproduces: ") + issue.what)
        } else if let part, part.skip == nil {
            mark = "✔"
        } else {
            mark = "–"
            notes.append("skipped: " + (part?.skip?.reason ?? "teams did not get that far in the meeting they share"))
            // Teams failed first, so this is still owed.
            if part == nil, status == "✖" { toRerun.insert(race.name) }
        }
        raceStatus = mark
        count(race.name, mark)
        say(String(format: "%@ %@ (%.1f s, in the same meeting) — %@", mark, race.name, part?.seconds ?? 0, race.summary))
        for note in notes { say("    · \(note)") }
        for failure in part?.failures ?? [] { say("    ✖ \(failure)") }
    }
    if status == "✖" || raceStatus == "✖" {
        for line in AppProcess.logSince(mark).suffix(25) { report.append("      | \(line)") }
    }
    if let stoppedBy {
        let rest = selected.filter { !reached.contains($0) }
        toRerun.formUnion(rest)
        if !rest.isEmpty { say("stopped: \(stoppedBy); not run: \(rest.joined(separator: ", "))") }
        break
    }
}
// Still open only when the run was stopped early.
let leftOpen = Context(quick: quick, real: real)
AXApp.quitAll(leftOpen)
for failure in leftOpen.failures { say("✖ \(failure)") }
if !leftOpen.failures.isEmpty { failed += 1 }
if let originalInput, InputDevice.defaultInput?.uid != originalInput.uid { _ = InputDevice.setDefaultInput(originalInput) }
say("\(passed) passed, \(failed) failed, \(skipped) skipped"
    + (reached.count < selected.count ? ", \(selected.count - reached.count) not run" : "")
    + (knownIssues > 0 ? ", \(knownIssues) known issue(s)" : ""))

if !keepApp, let state = AppProcess.running() { _ = AppProcess.signal(state.pid, SIGTERM) }
let out = URL(fileURLWithPath: "dist/e2e/report.txt")
try? FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
try? (report.joined(separator: "\n") + "\n").write(to: out, atomically: true, encoding: .utf8)
saveFailed(adding: toRerun, passed: toForget)
print("report: \(out.path)")
exit(failed == 0 ? 0 : 1)
