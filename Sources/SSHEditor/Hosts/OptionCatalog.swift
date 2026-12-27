import Foundation

/// The options of `ssh_config` that make sense for one host, with a line of help for each. Any other
/// option can still be typed by name.
struct OptionInfo: Identifiable {
    let keyword: String
    let help: String
    /// The values to pick from; empty for free text.
    var choices: [String] = []
    var example = ""

    var id: String { keyword.lowercased() }

    static func named(_ keyword: String) -> OptionInfo? { byKey[keyword.lowercased()] }
    private static let byKey = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    private static func yesNo(_ keyword: String, _ help: String) -> OptionInfo { OptionInfo(keyword: keyword, help: help, choices: ["yes", "no"]) }
    private static func pick(_ keyword: String, _ help: String, _ choices: String) -> OptionInfo {
        OptionInfo(keyword: keyword, help: help, choices: choices.split(separator: " ").map(String.init))
    }
    private static func text(_ keyword: String, _ help: String, _ example: String = "") -> OptionInfo { OptionInfo(keyword: keyword, help: help, example: example) }

    static let all: [OptionInfo] = [
        // Used most
        text("LocalForward", "Opens a port on this Mac that leads to an address the server can reach.", "8080 localhost:80"),
        text("RemoteForward", "Opens a port on the server that leads to an address this Mac can reach.", "9000 localhost:3000"),
        text("DynamicForward", "Opens a SOCKS proxy on this Mac that goes out through the server.", "1080"),
        yesNo("ForwardAgent", "Lets the server use the keys in your agent. Only for servers you trust."),
        yesNo("IdentitiesOnly", "Offers only the keys named here, not every key in the agent."),
        text("ServerAliveInterval", "Seconds of silence before ssh checks that the server still answers.", "30"),
        text("ServerAliveCountMax", "How many of those checks may go unanswered before ssh disconnects.", "3"),
        text("ConnectTimeout", "Seconds to wait for the server when connecting.", "10"),
        pick("StrictHostKeyChecking", "What to do about a host key that is new or has changed.", "ask accept-new yes no"),
        text("HostKeyAlias", "The name to look up in known_hosts instead of the address.", "192.0.2.10"),
        text("RemoteCommand", "A command to run on the server instead of a shell.", "tmux new -A -s main"),
        pick("RequestTTY", "Whether to ask for a terminal on the server.", "auto yes no force"),
        yesNo("Compression", "Compresses the data. Helps on slow links only."),
        text("SendEnv", "Environment variables of this Mac to send.", "LANG LC_*"),
        text("SetEnv", "Environment variables to set on the server.", "TERM=xterm-256color"),
        // Signing in
        text("IdentityAgent", "The socket of the agent to use, such as 1Password’s.", "~/.agent.sock"),
        text("CertificateFile", "A certificate that goes with a key.", "~/.ssh/id_ed25519-cert.pub"),
        pick("AddKeysToAgent", "Adds a key to the agent after its first use.", "yes no ask confirm"),
        yesNo("UseKeychain", "Keeps key passphrases in the macOS keychain."),
        text("PreferredAuthentications", "The sign-in methods to try, in order.", "publickey,password"),
        yesNo("PubkeyAuthentication", "Whether to sign in with keys."),
        yesNo("PasswordAuthentication", "Whether to sign in with a password."),
        yesNo("KbdInteractiveAuthentication", "Whether to answer questions from the server, such as one-time codes."),
        yesNo("GSSAPIAuthentication", "Whether to sign in with Kerberos."),
        yesNo("GSSAPIDelegateCredentials", "Passes your Kerberos credentials to the server."),
        yesNo("HostbasedAuthentication", "Whether to sign in with this Mac’s own host key."),
        text("NumberOfPasswordPrompts", "How often to ask for a password.", "3"),
        text("PKCS11Provider", "The library of a smart card or security token."),
        text("SecurityKeyProvider", "The library for FIDO security keys."),
        yesNo("BatchMode", "Never asks for anything. For scripts."),
        // Server identity
        text("UserKnownHostsFile", "The files with known host keys.", "~/.ssh/known_hosts"),
        text("GlobalKnownHostsFile", "The files with known host keys for every user."),
        yesNo("HashKnownHosts", "Hides host names when adding them to known_hosts."),
        yesNo("CheckHostIP", "Also checks the server’s IP address in known_hosts."),
        pick("UpdateHostKeys", "Learns new host keys from a server that is already trusted.", "yes no ask"),
        pick("VerifyHostKeyDNS", "Checks the host key against DNS.", "yes no ask"),
        yesNo("VisualHostKey", "Draws the host key as a picture when connecting."),
        text("KnownHostsCommand", "A command that prints known host keys."),
        text("RevokedHostKeys", "A file of host keys to refuse."),
        pick("FingerprintHash", "How fingerprints are shown.", "sha256 md5"),
        yesNo("NoHostAuthenticationForLocalhost", "Skips host key checks for localhost."),
        // Connection
        pick("AddressFamily", "Which kind of address to use: any, IPv4 or IPv6.", "any inet inet6"),
        text("BindAddress", "The address of this Mac to connect from."),
        text("BindInterface", "The network interface to connect from.", "en0"),
        text("ConnectionAttempts", "How many times to try, one second apart.", "1"),
        yesNo("TCPKeepAlive", "Notices when the network connection is gone."),
        text("IPQoS", "The network priority: first for shells, then for file copies.", "af21 cs1"),
        text("RekeyLimit", "How much data or time before new encryption keys are agreed.", "1G 1h"),
        text("ChannelTimeout", "Closes parts of a connection that stay idle.", "session=1h"),
        pick("ControlMaster", "Shares one connection between several sessions.", "auto yes no ask autoask"),
        text("ControlPath", "The socket for a shared connection.", "~/.ssh/cm-%C"),
        text("ControlPersist", "How long a shared connection stays open without sessions.", "10m"),
        yesNo("ProxyUseFdpass", "The proxy command hands its connection over to ssh."),
        // Forwarding
        yesNo("ExitOnForwardFailure", "Disconnects if a port can’t be forwarded."),
        yesNo("GatewayPorts", "Lets other computers use the ports opened on this Mac."),
        yesNo("ClearAllForwardings", "Ignores every forward set in the config."),
        text("PermitRemoteOpen", "Where the server may connect through a remote SOCKS proxy.", "example.com:443"),
        yesNo("StreamLocalBindUnlink", "Replaces an old socket file when forwarding to one."),
        text("StreamLocalBindMask", "The permissions of forwarded socket files.", "0177"),
        yesNo("ForwardX11", "Shows graphical X11 apps from the server on this Mac."),
        yesNo("ForwardX11Trusted", "Gives those X11 apps full access to the display."),
        text("ForwardX11Timeout", "How long untrusted X11 apps may connect.", "20m"),
        text("XAuthLocation", "The path of the xauth program."),
        pick("Tunnel", "Forwards a whole network device.", "no yes point-to-point ethernet"),
        text("TunnelDevice", "The network devices to use on both sides.", "any:any"),
        // Session
        pick("SessionType", "Runs nothing, a subsystem, or a normal session.", "default none subsystem"),
        yesNo("StdinNull", "Doesn’t read from the keyboard."),
        yesNo("ForkAfterAuthentication", "Goes to the background after signing in."),
        yesNo("PermitLocalCommand", "Allows LocalCommand to run."),
        text("LocalCommand", "A command to run on this Mac after connecting."),
        text("EscapeChar", "The key that starts ssh’s own commands.", "~"),
        yesNo("EnableEscapeCommandline", "Allows the ~C command line."),
        pick("ObscureKeystrokeTiming", "Hides the rhythm of your typing on the network.", "yes no"),
        // Algorithms
        text("Ciphers", "The encryption methods to allow, in order."),
        text("MACs", "The integrity checks to allow, in order."),
        text("KexAlgorithms", "The key exchange methods to allow, in order."),
        text("HostKeyAlgorithms", "The kinds of host key to accept, in order.", "+ssh-rsa"),
        text("PubkeyAcceptedAlgorithms", "The kinds of key to sign in with.", "+ssh-rsa"),
        text("HostbasedAcceptedAlgorithms", "The kinds of key for host-based sign-in."),
        text("CASignatureAlgorithms", "The signatures to accept on certificates."),
        text("RequiredRSASize", "The smallest RSA key to accept, in bits.", "2048"),
        // Names
        pick("CanonicalizeHostname", "Completes short host names with a domain.", "no yes always"),
        text("CanonicalDomains", "The domains to try for short names.", "example.com"),
        yesNo("CanonicalizeFallbackLocal", "Uses the system’s lookup if no domain fits."),
        text("CanonicalizeMaxDots", "How many dots a name may have to be completed.", "1"),
        text("CanonicalizePermittedCNAMEs", "Which aliases in DNS to follow.", "*.example.com:*.example.net"),
        // Log
        pick("LogLevel", "How much ssh says.", "INFO QUIET FATAL ERROR VERBOSE DEBUG DEBUG2 DEBUG3"),
        text("LogVerbose", "Extra messages from parts of ssh’s own code."),
        text("SyslogFacility", "Which system log to use.", "USER"),
        text("IgnoreUnknown", "Options that older versions of ssh may skip.", "UseKeychain"),
        text("Tag", "A label that Match tagged can look for."),
    ]
}
