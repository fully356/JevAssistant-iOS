import Foundation

/// Reads the code-signing expiry from the app's own embedded provisioning
/// profile. A free Apple ID issues 7-day profiles; once one lapses the app
/// stops launching until it is resigned and reinstalled.
///
/// iOS has no `security cms` command, so we strip the XML plist out of the
/// CMS envelope directly. Apple embeds the plist verbatim inside the PKCS#7
/// blob, which makes byte-level extraction stable across Xcode versions.
struct SigningInfo {
    let expirationDate: Date
    let profileName: String?
    let teamID: String?

    /// Parse a raw `embedded.mobileprovision` file. Kept separate from
    /// `current()` so the parser can be unit-tested with a fixture.
    static func parse(_ data: Data) -> SigningInfo? {
        guard let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<?xml"),
              let end = text.range(of: "</plist>", range: start.lowerBound..<text.endIndex),
              let plistData = String(text[start.lowerBound..<end.upperBound])
                .data(using: .isoLatin1),
              let plist = try? PropertyListSerialization.propertyList(
                  from: plistData, format: nil) as? [String: Any],
              let expiry = plist["ExpirationDate"] as? Date
        else { return nil }

        return SigningInfo(
            expirationDate: expiry,
            profileName: plist["AppIDName"] as? String,
            teamID: (plist["TeamIdentifier"] as? [String])?.first
        )
    }

    /// Nil on Simulator and App Store builds, which carry no development
    /// profile in the bundle.
    static func current() -> SigningInfo? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url)
        else { return nil }
        return parse(data)
    }

    var isExpired: Bool { expirationDate <= Date() }

    /// Whole days left, rounded up — a few hours left still reads "1 day",
    /// which is what a user needs to see before the app stops launching.
    var daysRemaining: Int {
        let seconds = expirationDate.timeIntervalSinceNow
        guard seconds > 0 else { return 0 }
        return Int(ceil(seconds / 86_400))
    }

    var isExpiringSoon: Bool { !isExpired && daysRemaining <= 3 }

    var expiryText: String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: expirationDate)
    }

    var remainingText: String {
        if isExpired { return "已过期，需重新签名安装" }
        let seconds = expirationDate.timeIntervalSinceNow
        if seconds < 3_600 { return "剩余不到 1 小时" }
        if seconds < 86_400 { return "剩余约 \(Int(seconds / 3_600)) 小时" }
        return "剩余 \(daysRemaining) 天"
    }
}
