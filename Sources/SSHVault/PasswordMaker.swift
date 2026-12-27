import Foundation

/// Makes passwords from the system's secure random numbers.
public struct PasswordMaker: Equatable, Sendable {
    public static let lengths = 8...64

    public var length = 20
    public var hasSymbols = true
    public init() {}

    private static let sets = ["ABCDEFGHIJKLMNOPQRSTUVWXYZ", "abcdefghijklmnopqrstuvwxyz", "0123456789"].map(Array.init)
    /// Ones that sites rarely refuse.
    private static let symbols = Array("!@#%*-_=+?.")

    /// Has at least one of each kind, because many sites want that.
    public func make() -> String {
        let sets = Self.sets + (hasSymbols ? [Self.symbols] : []), all = sets.flatMap { $0 }
        var random = SystemRandomNumberGenerator()
        // Trying again keeps every fitting password equally likely; putting the kinds in by hand wouldn't.
        while true {
            let password = (0..<length.clamped(to: Self.lengths)).map { _ in all.randomElement(using: &random)! }
            if sets.allSatisfy({ set in password.contains { set.contains($0) } }) { return String(password) }
        }
    }
}

private extension Int {
    func clamped(to range: ClosedRange<Int>) -> Int { Swift.min(Swift.max(self, range.lowerBound), range.upperBound) }
}
