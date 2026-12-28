import Foundation

// SimpleMuteE2E [--quick] [--keep-app] [--list] [scenario ...]
// Drives a running (or freshly launched) --e2e build of SimpleMuteMac and checks what it
// does from outside: the device's mute, the audio that arrives, the app's own state.
let args = Array(CommandLine.arguments.dropFirst())
let quick = args.contains("--quick")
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

let unknown = names.filter { n in !Scenarios.all.contains { $0.name == n } }
guard unknown.isEmpty else { print("unknown scenario(s): \(unknown.joined(separator: ", ")); see --list"); exit(2) }
var chosen = names.isEmpty ? Scenarios.all : Scenarios.all.filter { names.contains($0.name) }
// Both need a Teams meeting: the race runs in the one `teams` starts.
let shareTeams = chosen.contains { $0.name == "teams" } && chosen.contains { $0.name == "teams-race" }
if shareTeams { chosen.removeAll { $0.name == "teams-race" } }

setvbuf(stdout, nil, _IOLBF, 0)
var report = ["SimpleMuteMac e2e \(ISO8601DateFormatter().string(from: Date()))\(quick ? " (quick)" : "")"]
func say(_ line: String) { print(line); report.append(line) }

do {
    if AppProcess.running() == nil { _ = try AppProcess.launch() }
} catch {
    print("✖ \(error)"); exit(2)
}
let originalInput = InputDevice.defaultInput
var passed = 0, failed = 0, skipped = 0, knownIssues = 0, ran = 0
/// Failed or never reached, for `./e2e.sh --failed`.
var toRerun = Set<String>(), done = Set<String>()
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
for scenario in chosen {
    let context = Context(quick: quick)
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
    if !context.failures.isEmpty { status = "✖"; failed += 1 }
    else if skippedBecause != nil { status = "–"; skipped += 1 }
    else if known?.reproduced == true { status = "!"; knownIssues += 1 }
    else { status = "✔"; passed += 1 }
    ran += 1
    if !context.latencies.isEmpty {
        context.note("sound stopped " + context.latencies.map { String(format: "%.0f", $0 * 1000) }.joined(separator: ", ") + " ms after each mute")
    }
    say(String(format: "%@ %@ (%.1f s) — %@", status, scenario.name, Date().timeIntervalSince(started), scenario.summary))
    for note in context.notes { say("    · \(note)") }
    for failure in context.failures { say("    ✖ \(failure)") }
    done.insert(scenario.name)
    if status == "✖" { toRerun.insert(scenario.name) }
    if context.sharesMeeting {
        let race = Scenarios.all.first { $0.name == "teams-race" }!
        let part = context.part
        let mark: String, note: String?
        if let error = part?.error { mark = "✖"; note = error; failed += 1 }
        else if let issue = part?.issue {
            mark = issue.reproduced ? "!" : "✔"
            note = (issue.reproduced ? "known issue, still there: " : "no longer reproduces: ") + issue.what
            if issue.reproduced { knownIssues += 1 } else { passed += 1 }
        } else { mark = "–"; note = "skipped: " + (part?.skip?.reason ?? "teams did not get that far in the meeting they share"); skipped += 1 }
        say(String(format: "%@ %@ (%.1f s, in the same meeting) — %@", mark, race.name, part?.seconds ?? 0, race.summary))
        if let note { say("    · \(note)") }
        done.insert(race.name)
        if mark == "✖" { toRerun.insert(race.name) }
    }
    if status == "✖" {
        for line in AppProcess.logSince(mark).suffix(25) { report.append("      | \(line)") }
    }
    if let stoppedBy {
        let rest = chosen.drop { $0.name != scenario.name }.dropFirst().map(\.name)
        toRerun.formUnion(rest)
        if !rest.isEmpty { say("stopped: \(stoppedBy); not run: \(rest.joined(separator: ", "))") }
        break
    }
}
if let originalInput, InputDevice.defaultInput?.uid != originalInput.uid { _ = InputDevice.setDefaultInput(originalInput) }
say("\(passed) passed, \(failed) failed, \(skipped) skipped"
    + (ran < chosen.count ? ", \(chosen.count - ran) not run" : "")
    + (knownIssues > 0 ? ", \(knownIssues) known issue(s)" : ""))

if !keepApp, let state = AppProcess.running() { _ = AppProcess.signal(state.pid, SIGTERM) }
let out = URL(fileURLWithPath: "dist/e2e/report.txt")
try? FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
try? (report.joined(separator: "\n") + "\n").write(to: out, atomically: true, encoding: .utf8)
// What an earlier run left failing stays listed until it has been run again.
let failedList = URL(fileURLWithPath: "dist/e2e/failed.txt")
let earlier = Set(((try? String(contentsOf: failedList, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init))
let stillFailing = Scenarios.all.map(\.name).filter(earlier.subtracting(done).union(toRerun).contains)
try? stillFailing.map { $0 + "\n" }.joined().write(to: failedList, atomically: true, encoding: .utf8)
print("report: \(out.path)")
exit(failed == 0 ? 0 : 1)
