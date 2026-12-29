import XCTest
@testable import MiCuaderno_Sidecar

final class MiCuaderno_SidecarTests: XCTestCase {
    func testProbeProtocol() {
        XCTAssertEqual(ProbeProtocol.request, Data("MCD1".utf8))
        XCTAssertTrue(ProbeProtocol.validates(Data("OK01".utf8)))
        XCTAssertFalse(ProbeProtocol.validates(Data("OK".utf8)))
        XCTAssertFalse(ProbeProtocol.validates(Data("NO01".utf8)))
        XCTAssertFalse(ProbeProtocol.validates(nil))
    }
}
