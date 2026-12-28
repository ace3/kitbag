import Foundation
@preconcurrency import LocalAuthentication

/// Asks for Touch ID, or the Mac's password.
enum UserCheck {
    static var hasTouchID: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) }

    /// `reason` completes the sentence “Kitbag is trying to …”. Invalidating the context cancels it.
    static func isPresent(_ reason: String, _ context: LAContext = LAContext()) async -> Bool {
        #if DEBUG
        // Tests with a throwaway home have no finger.
        let environment = ProcessInfo.processInfo.environment
        if environment["KITBAG_HOME"] != nil, environment["KITBAG_TOUCH"] == "yes" { return true }
        #endif
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}
