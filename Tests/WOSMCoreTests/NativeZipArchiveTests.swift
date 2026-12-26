import XCTest
import WOSMNative

final class NativeZipArchiveTests: XCTestCase {
    func testReadsDeflatedAndStoredEntries() throws {
        let zip = try XCTUnwrap(Data(base64Encoded: "UEsDBBQAAAAIABUNm12FEUoNDQAAAAsAAAANAAAAZGlyL2hlbGxvLnR4dMtIzcnJVyjPL8pJAQBQSwMEFAAAAAgAFQ2bXROGuYsGAAAABAAAAAoAAABzdG9yZWQuYmluY2BkYgYAUEsBAhQDFAAAAAgAFQ2bXYURSg0NAAAACwAAAA0AAAAAAAAAAAAAAIABAAAAAGRpci9oZWxsby50eHRQSwECFAMUAAAACAAVDZtdE4a5iwYAAAAEAAAACgAAAAAAAAAAAAAAgAE4AAAAc3RvcmVkLmJpblBLBQYAAAAAAgACAHMAAABmAAAAAAA="))
        let entries = try XCTUnwrap(WOSMZipReadEntries(zip, 1_048_576, 16, nil) as? [[String: Any]])
        let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0["name"] as! String, $0["data"] as! Data) })
        XCTAssertEqual(byName["dir/hello.txt"], Data("hello world".utf8))
        XCTAssertEqual(byName["stored.bin"], Data([0, 1, 2, 3]))
    }

    func testRejectsOversizedAndTooManyEntries() throws {
        let zip = try XCTUnwrap(Data(base64Encoded: "UEsDBBQAAAAIABUNm12FEUoNDQAAAAsAAAANAAAAZGlyL2hlbGxvLnR4dMtIzcnJVyjPL8pJAQBQSwMEFAAAAAgAFQ2bXROGuYsGAAAABAAAAAoAAABzdG9yZWQuYmluY2BkYgYAUEsBAhQDFAAAAAgAFQ2bXYURSg0NAAAACwAAAA0AAAAAAAAAAAAAAIABAAAAAGRpci9oZWxsby50eHRQSwECFAMUAAAACAAVDZtdE4a5iwYAAAAEAAAACgAAAAAAAAAAAAAAgAE4AAAAc3RvcmVkLmJpblBLBQYAAAAAAgACAHMAAABmAAAAAAA="))
        var error: NSError?
        XCTAssertNil(WOSMZipReadEntries(zip, 4, 16, &error))
        XCTAssertNotNil(error)
        error = nil
        XCTAssertNil(WOSMZipReadEntries(zip, 1_048_576, 1, &error))
        XCTAssertNotNil(error)
    }

    func testGunzipAndLimits() throws {
        let gz = try XCTUnwrap(Data(base64Encoded: "H4sIABr8L2sC/6tWys9WsiopKk2tBQCQX9SnCwAAAA=="))
        let output = try XCTUnwrap(WOSMGunzip(gz, 1024, nil) as Data?)
        XCTAssertEqual(String(data: output, encoding: .utf8), "{\"ok\":true}")
        var error: NSError?
        XCTAssertNil(WOSMGunzip(gz, 4, &error))
        XCTAssertNotNil(error)
    }

    func testDigests() {
        XCTAssertEqual(WOSMSHA256Hex(Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(WOSMMD5Hex(Data("abc".utf8)), "900150983cd24fb0d6963f7d28e17f72")
    }
}
