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
if let i = args.firstIndex(of: "--app"), i + 1 < args.count { AppProcess.bundle = args[i + 1] }

let unknown = names.filter { n in !Scenarios.all.contains { $0.name == n } }
guard unknown.isEmpty else { print("unknown scenario(s): \(unknown.joined(separator: ", ")); see --list"); exit(2) }
let chosen = names.isEmpty ? Scenarios.all : Scenarios.all.filter { names.contains($0.name) }

setvbuf(stdout, nil, _IOLBF, 0)
var report = ["SimpleMuteMac e2e \(ISO8601DateFormatter().string(from: Date()))\(quick ? " (quick)" : "")"]
func say(_ line: String) { print(line); report.append(line) }

do {
    if AppProcess.running() == nil { _ = try AppProcess.launch() }
} catch {
    print("✖ \(error)"); exit(2)
}
let originalInput = InputDevice.defaultInput
var failed = 0, skipped = 0, knownIssues = 0
/// Inputs some process is running now; nil when they cannot be read.
func busyInputs() -> Set<String>? {
    InputDevice.checkedAll().map { Set($0.filter { $0.running != false }.map(\.uid)) }
}

for scenario in chosen {
    let context = Context(quick: quick)
    context.reset()
    // What was already in use is not this scenario's doing.
    let busyBefore = busyInputs()
    let mark = AppProcess.logMark()
    let started = Date()
    var status = "✔"
    do {
        try scenario.run(context)
        if !context.failures.isEmpty { status = "✖"; failed += 1 }
    } catch let known as KnownIssue {
        status = known.reproduced ? "!" : "✔"
        if known.reproduced { knownIssues += 1 }
        context.note((known.reproduced ? "known issue, still there: " : "no longer reproduces: ") + known.what)
        if !context.failures.isEmpty { status = "✖"; failed += 1 }
    } catch let skip as Skip {
        // A failure recorded before the scenario had to stop is still a failure.
        if context.failures.isEmpty { status = "–"; skipped += 1 } else { status = "✖"; failed += 1 }
        context.note("skipped: \(skip.reason)")
    } catch {
        status = "✖"; failed += 1
        context.expect(false, "\(error)")
    }
    context.reset()
    // A scenario that leaves a microphone open (a meeting app still in its meeting) fails
    // here, rather than the ones after it with "a microphone is in use".
    if let before = busyBefore {
        var left: Set<String> = []
        let idle = waitFor(10) {
            left = (busyInputs() ?? []).subtracting(before)
            return left.isEmpty
        }
        if !idle {
            let names = (InputDevice.checkedAll() ?? []).filter { left.contains($0.uid) }.map(\.name)
            context.expect(false, "left \(names.joined(separator: ", ")) in use (later results may be affected)")
            switch status {
            case "✖": break
            case "–": skipped -= 1; failed += 1
            case "!": knownIssues -= 1; failed += 1
            default: failed += 1
            }
            status = "✖"
        }
    } else {
        context.note("the inputs could not be read, so whether this left one in use is unknown")
    }
    if !context.latencies.isEmpty {
        context.note("sound stopped " + context.latencies.map { String(format: "%.0f", $0 * 1000) }.joined(separator: ", ") + " ms after each mute")
    }
    say(String(format: "%@ %@ (%.1f s) — %@", status, scenario.name, Date().timeIntervalSince(started), scenario.summary))
    for note in context.notes { say("    · \(note)") }
    for failure in context.failures { say("    ✖ \(failure)") }
    if status == "✖" {
        for line in AppProcess.logSince(mark).suffix(25) { report.append("      | \(line)") }
    }
}
if let originalInput, InputDevice.defaultInput?.uid != originalInput.uid { _ = InputDevice.setDefaultInput(originalInput) }
say("\(chosen.count - failed - skipped - knownIssues) passed, \(failed) failed, \(skipped) skipped"
    + (knownIssues > 0 ? ", \(knownIssues) known issue(s)" : ""))

if !keepApp, let state = AppProcess.running() { _ = AppProcess.signal(state.pid, SIGTERM) }
let out = URL(fileURLWithPath: "dist/e2e/report.txt")
try? FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
try? (report.joined(separator: "\n") + "\n").write(to: out, atomically: true, encoding: .utf8)
print("report: \(out.path)")
exit(failed == 0 ? 0 : 1)
