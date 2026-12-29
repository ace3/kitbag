# Next features: research

Checked on 29 December 2026, against version 1.18 of this app. The question is which of eight ideas Kitbag can build while it keeps running tools the user already has, instead of its own network code.

Claims link to the source that owns them. "Source" means the program's own code was read. "Tested" means it was run on macOS 15 (OpenSSH 9.9p2) without connecting to anything. Anything not confirmed says so, and is listed again at the end. No server was contacted for this note.

## Conclusions

| Idea | Feasible? | Main catch | Size |
|---|---|---|---|
| [Signing with our own certificate](#signing-without-a-paid-account) | Yes, very likely fixes the Accessibility problem | One key to guard for good. It cannot be revoked | Small |
| [Finished-command notifications](#notifications-for-finished-commands) | Yes. SwiftTerm already reads the messages | Exit codes need shell integration, also on the server | Small, then medium |
| [Port forwards](#port-forwards) | Yes, with `ssh` alone | A forward can look up while `localhost` reaches another program | Medium |
| [Listening ports](#listening-ports) | Yes | Without root, a server hides which program owns other users' ports | Small |
| [Server overview](#server-overview) | Yes for Linux with systemd | Every other system needs its own commands | Medium |
| [Containers](#containers) | Yes, by running `docker` on the server | Docker access is root access | Medium |
| [One command on several hosts](#one-command-on-several-hosts) | Yes | A shared jump host can start refusing connections | Medium |
| [Tailscale hosts](#tailscale) | Yes, as an import | The JSON format may change in any release | Small |

**What should change the order**

1. **Signing is nearly free and fixes a known annoyance.** `build.sh` already accepts `SIGN_IDENTITY`. Every release signed ad hoc costs each user another trip to the Accessibility settings, so the switch is worth more the earlier it happens.
2. **Terminal notifications are half done already.** The library reports OSC 9 and OSC 777. Kitbag only has to pass them on.
3. **Listening ports support port forwards.** The same list answers "is this port free?" and "is this forward really up?", so build it first or together.
4. **Overview, containers and several hosts share one part:** run a command on a host, with a time limit, and show the result per host. `RemoteTarget.arguments(running:)` already does most of this.

## Port forwards

**Verdict:** feasible with the system `ssh`. Run one background `ssh` for each host, owned by Kitbag, with a private control socket.

### Starting and stopping

- `-N` runs no remote command and is meant for forwarding (`man ssh`, 9.9p2; [online](https://man.openbsd.org/ssh)).
- `ssh -O` talks to a running master connection: `check`, `forward`, `cancel`, `stop` and `exit` (same page). So forwards can be added and removed without signing in again.
- `ExitOnForwardFailure=yes` ends `ssh` when a requested forward cannot be set up. It does **not** cover a destination that refuses connections later (`man ssh_config`, [online](https://man.openbsd.org/ssh_config)).
- Forwards do not use up sessions. A server with `MaxSessions 0` still permits forwarding ([sshd_config](https://man.openbsd.org/sshd_config)). A server can forbid forwarding with `AllowTcpForwarding`.

**A trap with the config's own forwards.** A host may already have `LocalForward` lines.

- `ssh -N -L … host` opens those as well. Tested with `ssh -G`: both forwards are listed.
- `ClearAllForwardings=yes` removes the ones on the command line too. Tested: none are left.
- `ssh -O forward` sends every forward it knows, including those from the config ([mux.c](https://github.com/openssh/openssh-portable/blob/V_9_9_P2/mux.c), `mux_client_forwards`).

A way that follows from this: start the master with `ClearAllForwardings=yes`, `ControlMaster=yes` and a private `ControlPath`. Then send each forward with `ssh -F /dev/null -S <socket> -O forward -L …`, so that the config adds nothing. `ConnectionTest.quietOptions` turns control sockets off, so forwards need their own list of options.

Keep the socket path short: macOS allows 104 bytes (`sys/un.h`). The manual advises `%C` in the name and a folder others cannot write to.

### Is it really up?

| Question | How to tell | What it does not prove |
|---|---|---|
| Is it signed in, with local ports open? | The control socket appears only after both ([ssh.c](https://github.com/openssh/openssh-portable/blob/V_9_9_P2/ssh.c), `ssh_session2`) | That the network still works |
| Is the process there? | `ssh -O check` | The master answers with its process number and sends nothing to the server ([mux.c](https://github.com/openssh/openssh-portable/blob/V_9_9_P2/mux.c), `mux_master_process_alive_check`) |
| Was one forward accepted? | `ssh -O forward` exits with 0 | That the destination answers |
| Does the destination answer? | Only a real connection shows it. On failure `ssh` logs `open failed` ([channels.c](https://github.com/openssh/openssh-portable/blob/V_9_9_P2/channels.c)) | |

**The most important catch.** `localhost` means two addresses, `127.0.0.1` and `::1`. `ssh` counts the forward as a success if it could open **either** one ([channels.c](https://github.com/openssh/openssh-portable/blob/V_9_9_P2/channels.c), `channel_setup_fwd_listener_tcpip`). If another program holds one of them, `ExitOnForwardFailure` does not notice, and a browser may reach the wrong program. Check that the port is free first, and bind to `127.0.0.1` by name.

### Port already in use

When a second connection opens a host whose `LocalForward` port is taken:

- By default `ssh` prints `Could not request local forwarding` and the session goes on without the forward.
- With `ExitOnForwardFailure=yes` it stops ([ssh.c](https://github.com/openssh/openssh-portable/blob/V_9_9_P2/ssh.c), `ssh_init_forwarding`).
- If both share one control socket, the master finds the same forward and simply says yes ([mux.c](https://github.com/openssh/openssh-portable/blob/V_9_9_P2/mux.c)).

So while Kitbag holds a config forward, a terminal to that host shows a harmless error, unless the config sets `ExitOnForwardFailure`.

### Sleep and network changes

- `ServerAliveInterval` is 0 (off) by default. With 15, and `ServerAliveCountMax` at its default 3, `ssh` gives up after about 45 seconds ([ssh_config](https://man.openbsd.org/ssh_config)).
- `ssh` does not reconnect by itself. Kitbag must start a new process, with growing pauses.
- macOS announces waking ([didWakeNotification](https://developer.apple.com/documentation/appkit/nsworkspace/didwakenotification)) and network changes ([NWPathMonitor](https://developer.apple.com/documentation/network/nwpathmonitor)). Restarting then is quicker than waiting for the 45 seconds. A restart also lets the Auto route choose again.
- Keys that ask before each use would ask at every reconnect. Offer a button for those instead of reconnecting alone.

### Jump hosts and Cloudflare

- **ProxyJump** works unchanged. `ssh` starts a second `ssh -W` for the jump host ([ssh.c](https://github.com/openssh/openssh-portable/blob/V_9_9_P2/ssh.c)). `-W` implies `ClearAllForwardings`, so the jump host's own forwards stay closed. Settings for the target are generally not applied to jump hosts ([ssh_config](https://man.openbsd.org/ssh_config)).
- **ProxyCommand** with `cloudflared` works too, and `ssh` ends the helper when it exits ([ssh.c](https://github.com/openssh/openssh-portable/blob/V_9_9_P2/ssh.c)). Two points from Cloudflare: it [opens a browser window](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/use-cases/ssh/ssh-cloudflared-authentication/) to sign in, and [long connections may close unexpectedly](https://developers.cloudflare.com/cloudflare-one/access-controls/applications/non-http/cloudflared-authentication/). Check the sign-in before each automatic reconnect, as the connection test does already, or a browser window opens on its own.

## Listening ports

**Verdict:** feasible on both sides. Names of other users' programs need root.

| Where | Command | Without root |
|---|---|---|
| This Mac | `lsof -nP -iTCP -sTCP:LISTEN -F pcLun` | Tested: only the user's own processes. `-F` is made for other programs to read (`man lsof`, 4.91) |
| This Mac | `netstat -anvp tcp` | Tested: also gives process numbers for root's listeners, and `ps -p` then gives the owner |
| Linux | `ss -Htln`, with `-p` for programs ([ss](https://github.com/iproute2/iproute2/blob/main/man/man8/ss.8)) | All ports. Programs only for your own processes |
| Linux without `ss` | `/proc/net/tcp` and `/proc/net/tcp6` | All ports with the owner's user number ([manual](https://git.kernel.org/pub/scm/docs/man-pages/man-pages.git/tree/man/man5/proc_pid_net.5)), no program |

- **Why programs are hidden on Linux.** `ss -p` looks through `/proc/<pid>/fd` ([ss.c](https://github.com/iproute2/iproute2/blob/main/misc/ss.c)). Reading another user's folder there needs the same right as debugging it ([proc_pid_fd](https://git.kernel.org/pub/scm/docs/man-pages/man-pages.git/tree/man/man5/proc_pid_fd.5)). Say "owned by another user" instead of leaving it empty.
- **Reading `/proc/net/tcp`.** Addresses are hexadecimal, and state `0A` is listening. The kernel calls this file [deprecated in favor of tcp_diag](https://docs.kernel.org/networking/proc_net_tcp.html), which `ss` uses, so keep it as the fallback.
- **Alpine** packages `ss` separately ([iproute2-ss](https://pkgs.alpinelinux.org/package/edge/main/x86_64/iproute2-ss)). BusyBox has `netstat -tln`; its `-p` is a build option ([netstat.c](https://github.com/mirror/busybox/blob/master/networking/netstat.c)).
- **FreeBSD** has [`sockstat -l`](https://man.freebsd.org/cgi/man.cgi?query=sockstat).
- **Good use of it:** a "Forward to this Mac" button next to each port on a server.

## Server overview

**Verdict:** feasible with one `ssh` command for each refresh. Support Linux first and say clearly when a value is missing.

| Value | Linux | Catch |
|---|---|---|
| Load | `/proc/loadavg` ([proc](https://docs.kernel.org/filesystems/proc.html)) | Compare with the number of processors |
| Processor use | First line of `/proc/stat`, read twice about a second apart | The numbers count since start-up, so one reading is no use. The kernel says its `iowait` is [not reliable](https://docs.kernel.org/filesystems/proc.html) |
| Memory | `MemTotal` and `MemAvailable` in `/proc/meminfo` | Use `MemAvailable`, not `MemFree`; it is the kernel's [own estimate](https://docs.kernel.org/filesystems/proc.html) of what new programs can use |
| Disks | `df -Pk` | `-P` and `-k` are in [POSIX](https://pubs.opengroup.org/onlinepubs/9799919799/utilities/df.html), so this works almost everywhere. Temporary file systems need filtering |
| Failed services | `systemctl list-units --failed --plain --no-legend --no-pager` | Only with systemd |

**JSON from `systemctl`.**

- `list-units --output=json` works from version 246: the code is in [v246](https://github.com/systemd/systemd/blob/v246/src/systemctl/systemctl.c) and not in [v245](https://github.com/systemd/systemd/blob/v245/src/systemctl/systemctl.c).
- The [manual](https://github.com/systemd/systemd/blob/main/man/systemctl.xml) describes `--output` only for `status`, so it is not promised.
- Plain text with `--plain --no-legend` also works on older servers. Unit names [contain no spaces](https://github.com/systemd/systemd/blob/main/man/systemd.unit.xml), so the first column is safe to read. Use that, and leave JSON out.

**Other systems.**

| System | Works | Does not |
|---|---|---|
| Alpine | `/proc`, `df -Pk` ([BusyBox](https://github.com/mirror/busybox/blob/master/coreutils/df.c)) | `systemctl`. OpenRC has [`rc-status`](https://wiki.alpinelinux.org/wiki/OpenRC) |
| macOS | `df -Pk`, `sysctl vm.loadavg` | Tested: no `/proc`, `ss` or `systemctl`. Memory needs `vm_stat` |
| FreeBSD | `df -Pk`, [`sysctl`](https://man.freebsd.org/cgi/man.cgi?query=sysctl&sektion=3) for load and memory | `systemctl`. Do not count on `/proc` |

Start with `uname -s` and choose from that. Send the script through `/bin/sh -c`, because the login shell can be fish. Refresh only while the page is open, and keep one connection for it: servers may block an address after many short ones.

## Containers

**Verdict:** feasible. Run `docker` on the server through `ssh`. Do not use a remote context.

| | `ssh host docker …` | `DOCKER_HOST=ssh://…` or a context |
|---|---|---|
| Needed on this Mac | Nothing | The `docker` command |
| Needed on the server | `docker` | `docker` 18.09 or later: it runs `docker system dial-stdio` there ([connhelper.go](https://github.com/docker/cli/blob/master/cli/connhelper/connhelper.go)) |
| Our `ssh` options | All of them | Docker starts `ssh` itself, so only the environment and the user's config reach it |
| Connections | One we control | One for each command, unless the config shares them, which Docker [recommends](https://docs.docker.com/engine/security/protect-access/) |
| Leaves behind | Nothing | A saved context, if one is made |

**Commands.**

- **List:** `docker ps -a --no-trunc --format '{{json .}}'` prints one JSON object on each line ([docs](https://docs.docker.com/reference/cli/docker/container/ls/)). The short form `--format json` came with [version 23](https://docs.docker.com/engine/release-notes/23.0/), so the long form reaches older servers.
- **Logs:** `docker logs -f --tail 200 <id>` ([docs](https://docs.docker.com/reference/cli/docker/container/logs/)). Without `--tail` it sends everything first.
- **Shell:** `ssh -t host docker exec -it <id> sh` in a normal terminal tab ([docs](https://docs.docker.com/reference/cli/docker/container/exec/)). Not every image has a shell.
- Quote names and check them against a strict pattern: the server's shell reads the whole line.

**Podman.** It offers a [command line like Docker's](https://github.com/containers/podman/blob/main/docs/source/markdown/podman.1.md), but `podman ps --format json` prints **one array** with its own field names ([ps.go](https://github.com/containers/podman/blob/main/cmd/podman/containers/ps.go)). It needs a second, small reader. Most of its commands run as an ordinary user, and then show only that user's containers.

**Security.** Docker says its group [grants root-level privileges](https://docs.docker.com/engine/install/linux-postinstall/), because a container can [change the host's files without any restriction](https://docs.docker.com/engine/security/). For Kitbag:

- Never offer to add a user to the group with a click. Explain what it means and link to Docker.
- An AI agent allowed to run `docker` on a host has root there. The approval should say so.
- Begin with list, logs and shell. Stop and restart ask first. Leave delete out.

## Tailscale

**Verdict:** feasible as "Add from Tailscale", like the Google Cloud list.

- `tailscale status --json` has what a host needs for each device: `HostName`, `DNSName`, `OS`, `TailscaleIPs`, `Online` and `LastSeen` ([ipnstate.go](https://github.com/tailscale/tailscale/blob/main/ipn/ipnstate/ipnstate.go)).
- **The format is declared unstable.** The command's own help says it "has changed between releases and might change more" ([status.go](https://github.com/tailscale/tailscale/blob/main/cmd/tailscale/cli/status.go)). Read only those few fields, treat all as optional, and copy the result into a normal host. Nothing breaks later if the format changes.
- `HostName` is not always unique, by the same source. Use `DNSName`, without its final dot. `Online` means connected to Tailscale's control server, not that SSH answers.
- It gives no user name or port, so the user fills those in.

**Tailscale SSH is mostly invisible to the client.**

- It [takes over port 22](https://tailscale.com/kb/1193/tailscale-ssh) on the device's Tailscale address and signs the user in by device, without an SSH key. Ordinary `ssh` still works.
- With check mode, the user must sign in again in a browser, by default every 12 hours (same page). `BatchMode` cannot do that, so the connection test and background jobs need a clear message.
- `tailscale ssh` only wraps the system `ssh`. It adds host keys from Tailscale and is not in the Mac App Store version ([ssh.go](https://github.com/tailscale/tailscale/blob/main/cmd/tailscale/cli/ssh.go)). Kitbag does not need it.

## Signing without a paid account

**Verdict:** feasible and small. A self-signed certificate gives Kitbag a lasting identity. It changes nothing about the first-open warning.

### Why permissions are lost now

- macOS stores an app's **designated requirement** with each privacy permission, and checks each new version against it ([TN3127](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements)).
- For ad hoc code that requirement is "tied to that specific version of the code", so macOS "can't reliably track the identity" (same note).
- Tested: `codesign -d -r-` on Kitbag prints `cdhash H"…"`. Apple's code makes exactly that for ad hoc signatures ([StaticCode.cpp](https://github.com/apple-oss-distributions/Security/blob/main/OSX/libsecurity_codesigning/lib/StaticCode.cpp)).

### What a self-signed certificate changes

- For a certificate that is not from Apple, macOS makes the requirement from the app's identifier and the **hash of the certificate** ([drmaker.cpp](https://github.com/apple-oss-distributions/Security/blob/main/OSX/libsecurity_codesigning/lib/drmaker.cpp)). Tested: code with a non-Apple certificate shows `identifier "…" and certificate root = H"…"`. Nothing in it depends on the version.
- Apple says a self-signed identity ["can usually be used"](https://developer.apple.com/library/archive/technotes/tn2206/_index.html) and brings the benefits of being signed, depending on the policy of the part of macOS that checks.
- The user's Mac does not have to trust the certificate. Without the word `trusted` in the requirement, [trust is not checked](https://developer.apple.com/library/archive/documentation/Security/Conceptual/CodeSigningGuide/RequirementLang/RequirementLang.html).
- Other Mac apps that need Accessibility do this without a paid account: [AeroSpace](https://github.com/nikitabobko/AeroSpace/blob/main/dev-docs/development.md) and [yabai's build from source](https://github.com/koekeishiya/yabai/wiki/Installing-yabai-(from-HEAD)).

| | Ad hoc (now) | Self-signed | Developer ID (paid) |
|---|---|---|---|
| Permissions after an update | Lost | Kept, by Apple's description | Kept |
| "Open Anyway" for a download | Needed | **Still needed** | Not needed once notarized |
| Restricted entitlements, such as FSKit | No | No | With a profile |
| Can be revoked | Nothing to revoke | **No** | Yes |

**Gatekeeper stays the same.** By default it wants software from a registered developer that Apple has [notarized](https://support.apple.com/guide/security/gatekeeper-and-runtime-protection-sec5599b66df/web). A self-signed app is neither, so the steps in the README stay as they are.

### Existing users

They must allow Accessibility **once more**. The stored requirement names the old version's hash, which no new version can match. After that, updates should keep it. Say so in the release notes, and keep the hint in Settings for that one release.

### The key

- **Whoever has it can sign an app that macOS takes for Kitbag,** and that app gets Kitbag's permission to see typing in every app. Apple's warning: a self-signed identity can [never be revoked](https://developer.apple.com/library/archive/technotes/tn2206/_index.html).
- Keep it out of the repository and out of GitHub Actions. Releases are built on one Mac, so it can stay in a keychain there, with an encrypted copy offline.
- **Losing it, or making a new certificate, costs every user the permission once more,** because the requirement holds the certificate's hash. Choose a long life. An expired certificate is less of a problem: Apple says signatures made with one [are still accepted](https://developer.apple.com/library/archive/technotes/tn2206/_index.html), apart from Developer ID.
- **Own certificate authority instead?** With a requirement that names the authority, signing certificates can be replaced later (same note). It is more to look after, and Apple [advises against](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements) writing requirements by hand. One certificate is enough here.
- The name in the certificate is public in every copy of the app. Use "Kitbag", not a person's name.
- People who build from source keep the ad hoc default. Their copy and the released one count as different apps.

**The work:** make the certificate once with Keychain Access, set `SIGN_IDENTITY` for `--package`, and let the build stop if a release would be ad hoc. Compare `codesign -d -r-` of two releases before publishing.

## One command on several hosts

**Verdict:** feasible. Start one ordinary `ssh` for each host, a few at a time.

- **Limits on the server.** `MaxStartups` is `10:30:100`: from 10 connections that have not signed in yet, some are refused at random. `MaxSessions` is 10 sessions on one shared connection ([sshd_config](https://man.openbsd.org/sshd_config)).
- **The jump host is the weak point.** Different targets do not add up, but every target behind one jump host opens a connection to it. Run about 5 at once, fewer behind a shared jump host.
- **Penalties.** Since [OpenSSH 9.8](https://www.openssh.com/txt/release-9.8) a server blocks addresses that keep failing to sign in, and this is on by default. Do not retry failed sign-ins on their own.
- **Never ask.** Use `BatchMode=yes`, a `ConnectTimeout` and no new host keys, as `quietOptions` does. Keys that ask before each use would ask once for each host: leave those hosts out, or ask first.
- **Results.** `ssh` exits with the command's own code, or 255 for its own errors ([ssh](https://man.openbsd.org/ssh)). A command can also return 255, so say "could not connect, or returned 255". Keep output and errors apart, limit the size for each host, and group equal answers.
- **Safety.** Show the exact command and the list of hosts before it runs. Offer "try on one host first". Stopping the local `ssh` does not promise that the command on the server stops.

## Notifications for finished commands

**Verdict:** feasible, in two steps.

| Message | Who defines it | SwiftTerm 1.99.6 |
|---|---|---|
| OSC 9: text | [iTerm2](https://iterm2.com/documentation-escape-codes.html) | Calls `notify`, with an empty title |
| OSC 9;4: progress | iTerm2, same page | Calls `progressReport` |
| OSC 777: title and text | No specification found | Calls `notify` |
| OSC 99: rich notification | [kitty](https://sw.kovidgoyal.net/kitty/desktop-notifications/) | Not handled, but can be observed |
| OSC 133: prompt, command, end | [Proposal by Per Bothner](https://gitlab.freedesktop.org/Per_Bothner/specifications/-/blob/master/proposals/semantic-prompts.md), also in [VS Code](https://code.visualstudio.com/docs/terminal/shell-integration) | Marks prompts and output. **Drops the exit code** and tells the app nothing |

The SwiftTerm column was read in its source: `EscapeSequenceParser.swift`, `Terminal.swift` and `TerminalViewDelegate.swift`. None of these messages is a formal standard.

**Step 1, small.** Implement `notify` in the terminal's delegate and show a macOS notification while the tab is not in front. It works through `ssh` too, because the text comes through the terminal.

- Any program can send these, even a file shown with `cat`. SwiftTerm's own notes warn of this. Show the tab's name as the sender, limit length and number, and never act on the content.

**Step 2, medium.** "Tell me when this command ends."

- `C` marks the start of a command and `D;<code>` its end. SwiftTerm's `observeOscEvents(codes: [133])` passes them on, so the library needs no change.
- The shell must send them. Kitbag can add this to the shells it starts on this Mac. On servers the user must add a few lines to the shell's settings. Do not change files there without asking.
- SwiftTerm ignores OSC 133 while a full-screen program is in front. tmux may not pass it on.
- **Without any setup:** notify when a chosen tab has been quiet for some time. Less exact, but it works on every server.

## Not verified

- **Accessibility with a self-signed certificate.** TN3127 describes the mechanism with the microphone as its example. That Accessibility works the same way was not found in Apple's words and not tested, because that needs a certificate and a permission change. Try it with two test builds before promising it.
- **That code signed with an untrusted self-signed certificate opens on another Mac** exactly as an ad hoc app does, after "Open Anyway". Not tested.
- **The notification permission** may or may not carry over when the signature changes.
- **Everything that needs a server:** the order of control socket and forwards, forwards that open only one of two addresses, and busy ports were read in the source of OpenSSH 9.9p2, not run. Reconnecting after sleep was not tried.
- **`docker`, `podman` and `tailscale`** were read in their documentation and source, not run.
- **Older servers:** exact versions of `docker` and `systemd` in common Linux releases were not checked.
- **FreeBSD's `/proc`** and BusyBox's exact build options in Alpine were not confirmed.
- **OSC 777:** where it first came from. **tmux:** version 3.6b drops OSC 9. It passes on a wrapped one with `allow-passthrough on` (tested later, on a Mac). OSC 777 and 133 were not tried.
- **About 5 hosts at once** is a judgement from the documented limits, not a measured number.
