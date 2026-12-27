import XCTest
@testable import LoomKit

final class PairingLineTests: XCTestCase {
    private let token = String(repeating: "a1", count: 32)

    func testTheLineSplitsIntoAnAddressAndACredential() {
        let line = PairingLine(" wss://box.tail0.ts.net:8443#\(token)\n")
        XCTAssertEqual(line?.address, "wss://box.tail0.ts.net:8443")
        XCTAssertEqual(line?.token, token)
    }

    func testAnythingElseIsNotAPairingLine() {
        for text in ["wss://box.ts.net", "wss://box.ts.net#short", "https://box.ts.net#\(token)", "#\(token)", "wss://box#\(token)#more"] {
            XCTAssertNil(PairingLine(text), text)
        }
    }
}
