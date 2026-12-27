import Foundation

/// Removes anything that looks like a token from text that will be shown or kept.
public enum Secrets {
    /// Signed web tokens, long unbroken strings, and whatever follows an option or name that announces a secret.
    /// Paths and fingerprints (`SHA256:…`) stay readable.
    public static func removed(from text: String) -> String {
        var text = text
        for (pattern, replacement) in [
            (#"eyJ[A-Za-z0-9_\-]{8,}(\.[A-Za-z0-9_\-]*)*=*"#, "‹hidden›"),
            (#"(?i)(--(?:token|service-token-secret|service-token-id|secret|password)(?:=|\s+)|(?:token|secret|password)\s*[:=]\s*)("[^"]*"|\S+)"#, "$1‹hidden›"),
            (#"(?<![A-Za-z0-9+/=_\-:.])[A-Za-z0-9+_=\-]{40,}(?![A-Za-z0-9+/=_\-])"#, "‹hidden›"),
        ] {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return text
    }
}
