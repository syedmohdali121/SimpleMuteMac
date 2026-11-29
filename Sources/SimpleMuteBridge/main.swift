import Darwin
import Foundation
import SimpleMuteCore

// The browser's native-messaging host. A browser starts it when the SimpleMuteMac extension
// connects, with the extension's origin as the first argument, and talks to it over stdin
// and stdout. It only relays: messages go to and from the running app over a Unix socket,
// byte for byte, in the same framing. It needs no permissions of its own.

func send(_ object: [String: Any]) {
    guard let json = try? JSONSerialization.data(withJSONObject: object) else { return }
    let framed = NativeFraming.frame(json)
    framed.withUnsafeBytes { _ = write(STDOUT_FILENO, $0.baseAddress, $0.count) }
}

/// The program that launched this one: the browser, as far as the app is concerned.
func parentPath() -> String {
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
    let length = proc_pidpath(getppid(), &buffer, UInt32(buffer.count))
    return length > 0 ? String(cString: buffer) : ""
}

/// This program's own path, resolved: the app it serves is its neighbour in Contents/MacOS.
func ownPath() -> String {
    var size = UInt32(MAXPATHLEN) * 4
    var buffer = [CChar](repeating: 0, count: Int(size))
    guard _NSGetExecutablePath(&buffer, &size) == 0 else { return "" }
    return URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath().path
}

// A browser only starts this for the extension IDs in the host manifest; anything else
// starting it is not let through either.
let origin = CommandLine.arguments.dropFirst().first ?? ""
guard BridgeEndpoint.isAllowed(origin: origin) else {
    send(["type": "unavailable", "reason": "not started for the SimpleMuteMac extension"])
    exit(0)
}

let path = BridgeEndpoint.socket.path
let fd = socket(AF_UNIX, SOCK_STREAM, 0)
var address = sockaddr_un()
address.sun_family = sa_family_t(AF_UNIX)
let fits = path.utf8.count < MemoryLayout.size(ofValue: address.sun_path)
withUnsafeMutableBytes(of: &address.sun_path) { raw in
    path.utf8CString.withUnsafeBytes { raw.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0.prefix(raw.count))) }
}
let connected = fits && fd >= 0 && withUnsafePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
    }
}
guard connected else {
    send(["type": "unavailable", "reason": "SimpleMuteMac is not running"])
    exit(0)
}

// The socket must belong to the app this relay came with, run by this user: anything else
// listening there does not get to talk to the extension.
let app = URL(fileURLWithPath: ownPath()).deletingLastPathComponent().appendingPathComponent("SimpleMuteMac").path
guard BridgeEndpoint.peerExecutable(of: fd) == app else {
    send(["type": "unavailable", "reason": "the socket does not belong to SimpleMuteMac"])
    exit(0)
}

// Told first, before anything the extension sends: which extension and which browser.
let hello: [String: Any] = ["type": "relay", "origin": origin, "browser": parentPath()]
if let json = try? JSONSerialization.data(withJSONObject: hello) {
    let framed = NativeFraming.frame(json)
    framed.withUnsafeBytes { _ = write(fd, $0.baseAddress, $0.count) }
}

/// Copies one direction until it closes, then ends the relay: the browser closing stdin is
/// the extension disconnecting, and the app closing the socket is the app quitting.
func pump(from source: Int32, to destination: Int32) -> Never {
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
        let count = read(source, &buffer, buffer.count)
        if count <= 0 { exit(0) }
        var offset = 0
        while offset < count {
            let written = buffer[offset..<count].withUnsafeBytes { write(destination, $0.baseAddress, $0.count) }
            if written <= 0 { exit(0) }
            offset += written
        }
    }
}

signal(SIGPIPE, SIG_IGN)
Thread.detachNewThread { pump(from: fd, to: STDOUT_FILENO) }
pump(from: STDIN_FILENO, to: fd)
