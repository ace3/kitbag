import Foundation

/// The user's own shell on this Mac, started as other terminal apps do.
enum LocalShell {
    static var path: String {
        let own = getpwuid(getuid()).flatMap { $0.pointee.pw_shell.map { String(cString: $0) } } ?? ""
        return FileManager.default.isExecutableFile(atPath: own) ? own : "/bin/zsh"
    }

    /// The dash makes it a login shell, which reads the user's profile.
    static var name: String { "-" + (path as NSString).lastPathComponent }

    static func environment(home: String) -> [String: String] {
        var result = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("KITBAG_") && !$0.key.hasPrefix("XPC_") && $0.key != "__CFBundleIdentifier" }
        result["HOME"] = home
        result["SHELL"] = path
        result["TERM_PROGRAM"] = "Kitbag"
        result["TERM_PROGRAM_VERSION"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        // Programs would otherwise count letters outside of English wrongly. Not every language has every region.
        if result["LANG"] == nil {
            let own = Locale.current.identifier(.icu).prefix { $0 != "@" } + ".UTF-8"
            result["LANG"] = FileManager.default.fileExists(atPath: "/usr/share/locale/\(own)") ? String(own) : "en_US.UTF-8"
        }
        return result
    }
}

/// What the system knows about a program in a terminal.
enum ProcessFacts {
    static func folder(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard pid > 0, proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
    }

    static func name(of pid: pid_t) -> String? {
        var name = [UInt8](repeating: 0, count: 256)
        let count = proc_name(pid, &name, UInt32(name.count))
        return count > 0 ? String(decoding: name.prefix(Int(count)), as: UTF8.self) : nil
    }
}
