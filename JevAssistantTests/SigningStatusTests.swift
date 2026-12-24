import XCTest
@testable import JevAssistant

final class SigningStatusTests: XCTestCase {
    /// Mimic a real mobileprovision: arbitrary CMS bytes, a verbatim XML
    /// plist, then more CMS bytes.
    private func profile(expiry: Date,
                         name: String = "XC com jev assistant",
                         team: String = "S3A5CC7C4C") -> Data {
        let plist: [String: Any] = [
            "ExpirationDate": expiry,
            "AppIDName": name,
            "TeamIdentifier": [team]
        ]
        let payload = try! PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0)
        var data = Data("CMS-HEADER".utf8)
        data.append(payload)
        data.append(Data("-CMS-TRAILER".utf8))
        return data
    }

    func testParsesRealShape() {
        let expiry = Date().addingTimeInterval(3 * 86_400)
        let info = SigningInfo.parse(profile(expiry: expiry))
        XCTAssertNotNil(info)
        XCTAssertEqual(info?.profileName, "XC com jev assistant")
        XCTAssertEqual(info?.teamID, "S3A5CC7C4C")
        XCTAssertEqual(info?.expirationDate.timeIntervalSince1970 ?? 0,
                       expiry.timeIntervalSince1970, accuracy: 1)
    }

    func testDaysRemainingRoundsUp() {
        let info = SigningInfo.parse(
            profile(expiry: Date().addingTimeInterval(2.5 * 86_400)))!
        XCTAssertEqual(info.daysRemaining, 3)
        XCTAssertFalse(info.isExpired)
        XCTAssertTrue(info.isExpiringSoon)   // 3 days left still gets a heads-up
    }

    func testExpiringSoonAndExpired() {
        let soon = SigningInfo.parse(
            profile(expiry: Date().addingTimeInterval(2 * 86_400)))!
        XCTAssertTrue(soon.isExpiringSoon)
        XCTAssertTrue(soon.remainingText.contains("天"))

        let expired = SigningInfo.parse(
            profile(expiry: Date().addingTimeInterval(-60)))!
        XCTAssertTrue(expired.isExpired)
        XCTAssertEqual(expired.daysRemaining, 0)
        XCTAssertTrue(expired.remainingText.contains("已过期"))
    }

    func testHoursLeft() {
        let info = SigningInfo.parse(
            profile(expiry: Date().addingTimeInterval(3_600)))!
        XCTAssertTrue(info.remainingText.contains("小时"))
    }

    func testGarbageReturnsNil() {
        XCTAssertNil(SigningInfo.parse(Data("not a profile".utf8)))
        XCTAssertNil(SigningInfo.parse(Data()))
    }
}
