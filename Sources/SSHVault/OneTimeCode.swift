import CryptoKit
import Foundation

/// The codes that change every 30 seconds (TOTP, RFC 6238).
public struct OneTimeCode: Hashable, Sendable {
    enum Algorithm: String { case sha1 = "SHA1", sha256 = "SHA256", sha512 = "SHA512" }

    let key: Data
    let digits: Int
    public let period: Int
    let algorithm: Algorithm

    /// From an `otpauth://totp/…` address, which is what the QR code says, or from the key alone.
    public init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.lowercased().hasPrefix("otpauth:") else {
            guard let key = Self.decode(text) else { return nil }
            (self.key, digits, period, algorithm) = (key, 6, 30, .sha1)
            return
        }
        guard let parts = URLComponents(string: text), parts.host?.lowercased() == "totp" else { return nil }
        func value(_ name: String) -> String? { parts.queryItems?.first { $0.name.lowercased() == name }?.value }
        guard let key = Self.decode(value("secret") ?? ""), let digits = Int(value("digits") ?? "6"), (6...8).contains(digits),
              let period = Int(value("period") ?? "30"), (10...300).contains(period), let algorithm = Algorithm(rawValue: (value("algorithm") ?? "SHA1").uppercased()) else { return nil }
        (self.key, self.digits, self.period, self.algorithm) = (key, digits, period, algorithm)
    }

    init(key: Data, digits: Int, period: Int, algorithm: Algorithm) { (self.key, self.digits, self.period, self.algorithm) = (key, digits, period, algorithm) }

    public func code(at date: Date = Date()) -> String {
        let counter = withUnsafeBytes(of: UInt64(max(0, date.timeIntervalSince1970) / Double(period)).bigEndian) { Data($0) }, key = SymmetricKey(data: key)
        let hash = switch algorithm {
        case .sha1: Data(HMAC<Insecure.SHA1>.authenticationCode(for: counter, using: key))
        case .sha256: Data(HMAC<SHA256>.authenticationCode(for: counter, using: key))
        case .sha512: Data(HMAC<SHA512>.authenticationCode(for: counter, using: key))
        }
        let offset = Int(hash.last! & 0x0F)
        let number = hash[offset..<offset + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) } & 0x7FFF_FFFF
        let text = String(number % [1_000_000, 10_000_000, 100_000_000][digits - 6])
        return String(repeating: "0", count: digits - text.count) + text
    }

    public func secondsLeft(at date: Date = Date()) -> Int { period - Int(max(0, date.timeIntervalSince1970)) % period }

    /// Base32, as sites show it: with spaces or dashes, and in any case.
    private static func decode(_ text: String) -> Data? {
        var bits: UInt32 = 0, count = 0, data = Data()
        for character in text.uppercased() where character != " " && character != "-" && character != "=" {
            guard let value = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".firstIndex(of: character) else { return nil }
            bits = bits << 5 | UInt32("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".distance(from: "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".startIndex, to: value))
            count += 5
            if count >= 8 {
                count -= 8
                data.append(UInt8(truncatingIfNeeded: bits >> UInt32(count)))
            }
        }
        return data.count >= 5 ? data : nil
    }
}
