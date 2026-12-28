import Foundation

/// What a terminal is sent for a text, as if it had been pasted.
public enum TerminalInput {
    /// `isBracketed` when the program there tells pasted text from typed text; a shell then waits with all lines
    /// until Return. Without it, each line runs as it arrives.
    public static func bytes(_ code: String, isBracketed: Bool, runs: Bool) -> [UInt8] {
        // Control characters could press keys, or end the paste early.
        var text = Array(visible(code).utf8)
        if isBracketed { text = Array("\u{1B}[200~".utf8) + text + Array("\u{1B}[201~".utf8) } else { text = text.map { $0 == 0x0A ? 0x0D : $0 } }
        return text + (runs ? [0x0D] : [])
    }

    /// Without the line ends after the last line, which would run it.
    public static func visible(_ code: String) -> String {
        var text = String(String.UnicodeScalarView(code.replacing("\r\n", with: "\n").unicodeScalars.filter { $0 == "\n" || $0 == "\t" || !($0.value < 0x20 || (0x7F...0x9F).contains($0.value)) }))
        while text.hasSuffix("\n") { text.removeLast() }
        return text
    }
}
