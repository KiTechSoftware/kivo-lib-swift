import XCTest
@testable import Kivo
final class KivoTests:XCTestCase {
    func testRoundTrip() throws {
        let doc=try Kivo.read("host = \"localhost\"\nport = 8080\n")
        let canonical=Kivo.canonical(doc)
        XCTAssertEqual(Kivo.canonical(try Kivo.read(canonical)),canonical)
    }
    func testColonOverrides() throws {
        XCTAssertEqual(Kivo.canonical(try Kivo.read("x = 1\nx := 2")), Kivo.canonical(try Kivo.read("x = 2")))
        for source in ["x := 2", "a = [x := 2]", "x = 1\nx (@tag = true) := 2"] {
            XCTAssertThrowsError(try Kivo.read(source))
        }
    }
    func testDuplicate() {
        XCTAssertThrowsError(try Kivo.read("x = 1\nx = 2\n"))
    }
}
