import XCTest
@testable import MiCuaderno_Sidecar

final class MiCuaderno_SidecarTests: XCTestCase {
    func testInvitationFormat() {
        let pin=String(repeating:"a",count:64), invite=String(repeating:"0",count:48)
        let parsed=PairInvitation("MCD2:"+pin+":"+invite)
        XCTAssertEqual(parsed?.fingerprint,pin)
        XCTAssertEqual(parsed?.invite,invite)
        XCTAssertNil(PairInvitation("MCD1:"+pin+":"+invite))
        XCTAssertNil(PairInvitation("MCD2:"+pin+":bad"))
        XCTAssertNil(PairInvitation("MCD2:"+String(repeating:"z",count:64)+":"+invite))
    }
}
