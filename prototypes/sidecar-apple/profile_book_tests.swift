// Compiled against the exact profile definitions extracted from ContentView.swift.
func check(_ condition: Bool, _ message: String) {
    guard condition else { fatalError(message) }
}
func makeCredential(_ pin: Character, _ token: Character) -> PairCredential {
    PairCredential(fingerprint: String(repeating: pin, count: 64),
                   device: UUID().uuidString.lowercased(), token: String(repeating: token, count: 64))
}
func roundTrip(_ book: ProfileBook) throws -> ProfileBook {
    try ProfileBook.decode(JSONEncoder().encode(book))
}
func testProfiles() throws {
    let a = makeCredential("a", "1")
    let b = makeCredential("b", "2")
    let old = try JSONEncoder().encode(a)
    var book = try ProfileBook.decode(old)
    check(book.selected?.credential == a, "Legacy iMac credential must survive")
    check(book.profiles.count == 1, "Migrate exactly one profile")
    check(book.rename(a.fingerprint, name: "iMac de casa"), "Rename existing Mac")
    try book.authorize(b, name: "MacBook del cole")
    check(book.profiles.count == 2, "Both Macs remembered")
    check(book.selected?.credential == b, "Select newly authorized Mac")
    book = try roundTrip(book)
    check(book.selected?.credential == b, "Selection survives relaunch")
    check(book.choose(a.fingerprint), "Switch to iMac")
    check(book.selected?.credential == a && book.selected?.name == "iMac de casa", "Original token and alias preserved")
    check(!book.choose(String(repeating:"c",count:64)), "Unknown Mac cannot be selected")
    let renewed = PairCredential(fingerprint: a.fingerprint, device: UUID().uuidString.lowercased(), token: String(repeating:"3",count:64))
    try book.authorize(renewed, name: "")
    check(book.profiles.count == 2 && book.selected?.credential == renewed, "Re-pair replaces only matching profile")
    check(book.selected?.name == "iMac de casa", "Existing alias persists when re-pairing")
    check(book.profiles.first(where: {$0.id == b.fingerprint})?.credential == b, "No cross-Mac credential mix-up")
    check(book.remove(a.fingerprint), "Forget selected Mac")
    check(book.selected == nil && book.profiles.count == 1, "No silent switch after forgetting selected Mac")
    book = try roundTrip(book)
    check(book.selected == nil && book.profiles.first?.credential == b, "Removal survives restart; other Mac remains")
    check(book.choose(b.fingerprint), "Choose remaining Mac")
    check(book.remove(b.fingerprint), "Forget last Mac")
    book = try roundTrip(book)
    check(book.selected == nil && book.profiles.isEmpty, "Empty book persists without resurrecting legacy Mac")
    do {
        _ = try ProfileBook.decode(Data("{\"version\":4,\"profiles\":[]}".utf8))
        fatalError("Unknown format accepted")
    } catch {}
    do {
        _ = try ProfileBook.decode(Data("{\"fingerprint\":\"bad\"}".utf8))
        fatalError("Corruption accepted")
    } catch {}
    do {
        let invalid = PairCredential(fingerprint: a.fingerprint, device: a.device, token: "")
        try book.authorize(invalid, name: "Bad")
        fatalError("Invalid token accepted")
    } catch {}
    print("OK: migration, independent profiles, aliases, switching, persistence, replacement, removal and corrupt format")
}
func testPendingAttendance() throws {
    let a=makeCredential("a","4"), b=makeCredential("b","5")
    var book=ProfileBook()
    try book.authorize(a,name:"iMac")
    let op=AttendanceChange(day:"2027-01-08",student:"demo-01",state:"F",expected:0,
                            operation:UUID().uuidString.lowercased())
    check(book.queue(a.fingerprint,change:op),"Queue before sending")
    check(!book.queue(a.fingerprint,change:op),"One pending per Mac")
    try book.authorize(b,name:"MacBook")
    check(book.selected?.pending == nil,"Do not send iMac operation to MacBook")
    let other=AttendanceChange(day:"2027-01-08",student:"demo-02",state:"R",expected:1,
                                operation:UUID().uuidString.lowercased())
    check(book.queue(b.fingerprint,change:other),"Separate pending operation")
    book=try roundTrip(book)
    check(book.selected?.pending == other,"MacBook pending survives app restart")
    check(book.choose(a.fingerprint),"Switch to iMac")
    check(book.selected?.pending == op,"iMac pending survives switching and restart")
    check(!book.complete(a.fingerprint,operation:other.operation),"Ignore receipt of another Mac")
    do {
        try book.authorize(a,name:"Re-pair without resolving")
        fatalError("Pending discarded by re-pair")
    } catch {}
    check(book.complete(a.fingerprint,operation:op.operation),"Only matching confirmation clears pending")
    check(book.choose(b.fingerprint) && book.selected?.pending == other,"Other pending unchanged")
    let invalid=AttendanceChange(day:"2027-02-31",student:"demo-02",state:"P",expected:0,operation:UUID().uuidString.lowercased())
    check(!invalid.isValid,"Invalid date")
    print("OK: pending mark survives restart and Mac switching, matching receipt, no cross-Mac sending")
}
try testProfiles()
try testPendingAttendance()
