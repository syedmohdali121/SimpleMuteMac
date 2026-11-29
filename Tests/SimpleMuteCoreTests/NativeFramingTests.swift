import XCTest
@testable import SimpleMuteCore

final class NativeFramingTests: XCTestCase {
    private func json(_ text: String) -> Data { Data(text.utf8) }

    func testFrameIsLittleEndianLengthThenBody() {
        let framed = NativeFraming.frame(json("{\"a\":1}"))
        XCTAssertEqual(Array(framed.prefix(4)), [7, 0, 0, 0])
        XCTAssertEqual(framed.dropFirst(4), json("{\"a\":1}"))
    }

    func testMessagesSplitAcrossReadsAreReassembled() throws {
        var decoder = NativeFraming.Decoder()
        let stream = NativeFraming.frame(json("{\"first\":true}")) + NativeFraming.frame(json("[2]"))
        var out: [Data] = []
        for byte in stream { out += try decoder.feed(Data([byte])) }
        XCTAssertEqual(out, [json("{\"first\":true}"), json("[2]")])
    }

    func testSeveralMessagesInOneRead() throws {
        var decoder = NativeFraming.Decoder()
        let stream = NativeFraming.frame(json("1")) + NativeFraming.frame(json("22"))
            + NativeFraming.frame(json("333")).prefix(5)
        XCTAssertEqual(try decoder.feed(stream), [json("1"), json("22")])
        XCTAssertEqual(try decoder.feed(Data("33".utf8)), [json("333")])
    }

    /// A length nobody sends is a stream out of step, not a message to wait for.
    func testZeroOrOversizedLengthBreaksTheStream() {
        var decoder = NativeFraming.Decoder()
        XCTAssertThrowsError(try decoder.feed(Data([0, 0, 0, 0])))
        var big = NativeFraming.Decoder()
        let length = UInt32(NativeFraming.maxMessage + 1).littleEndian
        XCTAssertThrowsError(try big.feed(withUnsafeBytes(of: length) { Data($0) })) {
            XCTAssertEqual($0 as? NativeFraming.Decoder.Failure, .badLength(UInt32(NativeFraming.maxMessage + 1)))
        }
    }
}
