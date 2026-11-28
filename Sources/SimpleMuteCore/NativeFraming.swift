import Foundation

/// The browser's native-messaging framing: each message is its UTF-8 JSON preceded by its
/// length as a 32-bit integer in native byte order (little-endian on every Mac). The same
/// framing runs end to end, browser ⇄ relay ⇄ app, so the relay only copies bytes.
public enum NativeFraming {
    /// The browser refuses anything larger from a host; nothing this app sends comes close,
    /// so a larger length is taken as a broken stream, not waited for.
    public static let maxMessage = 1 << 20

    public static func frame(_ json: Data) -> Data {
        var length = UInt32(json.count).littleEndian
        var out = Data(bytes: &length, count: 4)
        out.append(json)
        return out
    }

    /// Splits whole messages off the front of a stream.
    public struct Decoder {
        private var buffer = Data()

        public init() {}

        public enum Failure: Error, Equatable {
            /// A length of zero or above `maxMessage`: the stream is out of step for good.
            case badLength(UInt32)
        }

        /// Adds bytes read from the stream and returns every message now complete. Throws
        /// once the stream cannot be trusted; the connection should then be closed.
        public mutating func feed(_ bytes: Data) throws -> [Data] {
            buffer.append(bytes)
            var messages: [Data] = []
            while buffer.count >= 4 {
                let start = buffer.startIndex
                let length = buffer[start..<start + 4].enumerated().reduce(UInt32(0)) {
                    $0 | UInt32($1.element) << (8 * UInt32($1.offset))
                }
                guard length > 0, length <= UInt32(NativeFraming.maxMessage) else {
                    throw Failure.badLength(length)
                }
                guard buffer.count >= 4 + Int(length) else { break }
                messages.append(Data(buffer[start + 4..<start + 4 + Int(length)]))
                buffer.removeFirst(4 + Int(length))
            }
            return messages
        }
    }
}
