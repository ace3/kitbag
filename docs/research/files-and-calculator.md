# Files and calculator: research

Checked on 28 December 2026, against version 1.6 of this app. The question is whether Kitbag can take over remote file work (Cyberduck, Transmit, CloudMounter, the SFTP part of Termius) and notepad maths (Numi, Soulver), and what to build it on.

Claims link to the source that owns them. "Tested" means it was run on macOS 15 against temporary files. Anything not confirmed says so, and is listed again at the end.

## Conclusions

| Area | Recommendation | Main reason |
|---|---|---|
| SFTP | Write a small SFTP version 3 client in Swift that talks through the system `ssh` (`ssh -s host sftp`) | Jump hosts, `cloudflared`, `~/.ssh/config`, the agent and `known_hosts` keep working because `ssh` still does them. No new dependency |
| S3 | Extend the `aws` command approach already used by `S3Store` | The app still never sees the credentials |
| Other storage | Optional: drive an `rclone` the user installed. Do not build Google Drive or Dropbox sign-in | Google's checks for full Drive access cost time and money every year |
| Mounting | Leave out of the first version. Later, test `rclone nfsmount` as an experimental option | FSKit needs a paid Apple account. File Provider is unproven without one |
| Calculator engine | Write one in Swift, using `Decimal`, our own unit table and Foundation's dates and time zones | Soulver's engine is closed, libqalculate is GPL, and the other open engines do not read natural phrases |
| Rates | Off by default. When on, fetch one full daily table from Frankfurter, cache it, and show its date | No key, covers IDR and major crypto, and a full-table request does not show which currencies are used |

**What limits the design most**

1. **No paid certificate.** This rules out FSKit and leaves File Provider in doubt, so "remote disk in Finder" is the one Mountain Duck and CloudMounter feature the app cannot promise.
2. **The README promise.** "It makes no network requests itself" fits running `ssh`, `aws`, `rclone` or `curl`. It does not fit an S3 or SSH library inside the app.
3. **`CommandRunner` cannot stream.** It collects all output and then returns. SFTP and progress bars need a new long-lived process type with open input and output.
4. **The login shell can print text.** The app starts `ssh` through `zsh -l` so that `cloudflared` is found. Anything a startup file prints would land in front of the SFTP data (see [SFTP](#sftp)).
5. **MIT licence.** GPL code (Cyberduck, libqalculate) cannot be copied in or linked without the combined app falling under the GPL. Running a separate program is a different case.

## What the existing apps do

### Cyberduck

| Area | Features |
|---|---|
| [Protocols](https://docs.cyberduck.io/protocols/) | FTP, SFTP, WebDAV, SMB, S3 and compatible, Google Cloud Storage, Azure, Backblaze B2, OpenStack Swift, BlackPearl, OneDrive, SharePoint, Google Drive, Dropbox, Box, Nextcloud, ownCloud, DRACOON and more |
| [Browser](https://docs.cyberduck.io/cyberduck/browser/) | List and outline views, tabs, sortable columns, filter, recursive search, new file and folder, move, duplicate, server-side copy |
| [Edit](https://docs.cyberduck.io/cyberduck/edit/) | Downloads to a temporary folder, opens any editor, uploads on every save. Optional older versions kept on the server |
| [Transfers](https://docs.cyberduck.io/cyberduck/transfer/) | Saved transfer list, resume, stop, speed limit, one or several connections, and a prompt when a file exists (overwrite, compare, resume, rename, skip) |
| [Upload](https://docs.cyberduck.io/cyberduck/upload/) | Drag and drop, Dock, Services menu, optional temporary name that is renamed when complete |
| [Sync](https://docs.cyberduck.io/cyberduck/sync/) | Download, upload or mirror, with a preview to confirm. Manual only |
| [Bookmarks](https://docs.cyberduck.io/cyberduck/bookmarks/) and [sharing](https://docs.cyberduck.io/cyberduck/share/) | Saved connections, public and time-limited links |
| [Cryptomator](https://docs.cyberduck.io/cryptomator/) | Opens and creates client-side encrypted vaults (formats 7 and 8) |
| [Command line](https://docs.cyberduck.io/cli/) | `duck` lists, downloads, uploads, syncs, copies, moves, deletes and edits |

- **Its SSH support is narrower than the system `ssh`.** Cyberduck has its own config reader. It supports `ProxyJump`, `ProxyCommand` and `IdentityAgent`, but `Match` only for `host` and `user` ([SFTP docs](https://docs.cyberduck.io/protocols/sftp/)). This app's Auto route uses `Match exec`, so Cyberduck would not follow it.
- **Licence.** Cyberduck is [GPL](https://github.com/iterate-ch/cyberduck/blob/master/LICENSE.txt) version 3 and written in Java. Section 5(c) of that licence covers the whole of a combined work, so its code cannot go into an app that stays purely MIT. Copying behaviour is fine; copying code is not.
- **Mountain Duck** is the paid companion. It adds a disk in Finder with offline copies, background uploads, sync status, file locking and versions. Version 5 can use Apple's File Provider, with no driver or network mount ([product page](https://mountainduck.io/), [connect modes](https://docs.cyberduck.io/mountainduck/connect/)).

### What Transmit, CloudMounter and Termius add

- **[Transmit 5](https://help.panic.com/transmit/transmit5/features/):** two panes side by side, batch rename, an info sidebar, skip rules, a key manager, Open in Terminal, and synced favourites. [Sync](https://help.panic.com/transmit/transmit5/synchronize/) works between any two folders, local or remote, and has a Simulate button.
- **Transmit no longer mounts disks.** [Transmit Disk](https://help.panic.com/transmit/transmit5/transmit-disk/) ended with 5.6.0.
- **[CloudMounter](https://cloudmounter.net/mount-cloud-drive-mac.html):** mounts SFTP, FTP, WebDAV, S3, Google Drive, Dropbox, OneDrive, Box, Backblaze, MEGA, pCloud and OpenStack in Finder, with [client-side encryption](https://cloudmounter.net/cloud-encryption.html). Its [FAQ](https://cloudmounter.net/faq/) lists supported FUSE versions for the direct-download build. How the current build mounts without FUSE is not confirmed.
- **Termius:** its [documentation](https://termius.com/documentation) lists SFTP file management as a feature. The detailed SFTP page was not read.

**What this suggests for a first version.** Hosts are already in the app, so they serve as the bookmarks. A Files tab beside the Terminal tab, a transfer list, edit-on-save, and folder sync with a preview would cover the daily uses above, apart from mounting.

## SFTP

| Option | Jump hosts, `ProxyCommand`, config, agent, `known_hosts` | Progress | Resume | Licence and upkeep |
|---|---|---|---|---|
| **Own client over `ssh -s host sftp`** | All handled by the system `ssh` | Exact bytes | Yes, reads and writes take an offset | No dependency; we maintain the protocol code |
| System `/usr/bin/sftp` | All handled by the system `ssh` | None without a terminal | `reget`, `reput`, `-a` | Part of macOS |
| [Citadel](https://github.com/orlandos-nl/Citadel) | Jump hosts through its API only. No config, `ProxyCommand` or agent support found | Would need our code | Offsets | MIT, 0.12.1. Depends on a personal fork of swift-nio-ssh and several more packages |
| [swift-nio-ssh](https://github.com/apple/swift-nio-ssh) | None; no SFTP either | n/a | n/a | Apache 2.0. Its README says it is not a production-ready client. No RSA keys |
| [libssh2](https://libssh2.org/docs.html) | Has agent and `known_hosts` calls. No config or proxy calls | Would need our code | Seek calls | BSD 3-Clause. Last release 1.11.1, October 2024 |
| [mft](https://github.com/mplpl/mft) | Not checked in detail | Yes | Yes | LGPL 2.1; bundles libssh and OpenSSL |
| [rclone sftp](https://rclone.org/sftp/) | Own SSH library and own config. `--sftp-ssh` can run the system `ssh` instead | Yes | Not in place | MIT; must be installed |
| `rsync` over `ssh` | All handled by the system `ssh` | Yes | `--partial`, `--append` | macOS ships openrsync. Needs `rsync` on the server and cannot browse |

### Why not drive `/usr/bin/sftp`

macOS 15 ships OpenSSH 9.9p2. Its `sftp` accepts commands from standard input with `-b -` and stops at the first failure ([manual](https://man.openbsd.org/sftp)). Three problems showed up:

- **Listings are not safe to parse (tested).** Times are shown only to the minute, or only as a date for older files. Accented letters and emoji came out as octal codes in the default locale, and a file name containing a line break split one entry in two.
- **No progress (tested).** Batch mode turns the meter off ([sftp.c](https://github.com/openssh/openssh-portable/blob/V_9_9_P2/sftp.c)), and the meter prints only when standard output is a terminal the process owns ([progressmeter.c](https://github.com/openssh/openssh-portable/blob/V_9_9_P2/progressmeter.c)).
- **`-D` does not help.** It connects to a local server program, which is useful for tests.

### Why the direct route works

- `ssh -s` asks the server for a subsystem and is meant for uses such as SFTP ([ssh manual](https://man.openbsd.org/ssh)). `ssh` then passes raw bytes both ways.
- The protocol is [version 3 of the SFTP draft](https://datatracker.ietf.org/doc/html/draft-ietf-secsh-filexfer-02). It has about 20 request types and returns names, sizes, permissions and times as separate fields, so nothing is parsed from text.
- **Tested** with a short script against macOS's own `sftp-server`: listings returned exact names (including a line break and emoji), exact sizes and times to the second. Reading the second half of a 64 MB file from an offset also worked.
- OpenSSH adds [useful extensions](https://github.com/openssh/openssh-portable/blob/V_9_9_P2/PROTOCOL): replace-on-rename, disk space, server-side copy and size limits. The server lists the ones it has when the session starts.

### Details that matter for this app

- **Shell output.** Tested: a `.zprofile` that prints a line puts that line ahead of the program's output. Tested fix: keep the real output on a spare file descriptor and send the shell's own output to standard error. `/bin/sh -c 'exec 3>&1 1>&2; exec "$@"' sh /bin/zsh -l -c 'exec "$0" "$@" >&3 3>&-' …` delivered only the program's bytes.
- **Arguments.** `RemoteTarget.arguments` sets `StdinNull=yes`, which would close the SFTP input. `ConnectionTest.quietOptions` sets `SessionType=default`, and `ssh` 9.9 refuses that together with `-s` (tested). Use `SessionType=subsystem`, or leave the option out.
- **One connection, kept open.** The guide already warns that servers may block an address after many short connections. Use one SFTP process per open host, and send several requests at once for speed. `ControlMaster` could share a connection ([ssh_config](https://man.openbsd.org/ssh_config)), but `TerminalCommand` turns it off on purpose for keys that ask before each use.
- **Resume safely.** Appending to a file that has changed corrupts it; the `sftp` manual gives the same warning. Compare size and time first. Upload to a temporary name, then rename.
- **A server quirk.** OpenSSH takes the two symlink arguments in the opposite order from the draft (PROTOCOL, section 4.1).

## S3 and other storage

| Option | Credentials | Progress and resume | Cost to the app |
|---|---|---|---|
| **`aws` command** | Stay with `aws` | [`aws s3 cp`](https://docs.aws.amazon.com/cli/latest/reference/s3/cp.html) prints progress. [Failed uploads cannot be resumed](https://docs.aws.amazon.com/cli/latest/userguide/cli-services-s3-commands.html) | None; already used for sync |
| **`rclone`** ([MIT](https://rclone.org/licence/)) | In rclone's config, or AWS profiles through `env_auth` | [Remote-control API](https://rclone.org/rc/) reports jobs and bytes | User installs it, or we ship and update a large program |
| [Soto](https://github.com/soto-project/soto) (Apache 2.0) | App holds them | Would need our code | Large package; breaks the README promise |
| [aws-sdk-swift](https://github.com/awslabs/aws-sdk-swift) (Apache 2.0) | App holds them | Would need our code | Very large package; breaks the README promise |
| Signing requests ourselves | App holds them | Would need our code | AWS [advises](https://docs.aws.amazon.com/IAM/latest/UserGuide/reference_sigv.html) using its SDK or CLI instead |

- **S3 through `aws` covers browsing.** [`list-objects-v2`](https://docs.aws.amazon.com/cli/latest/reference/s3api/list-objects-v2.html) with a delimiter gives folders, and [`s3 presign`](https://docs.aws.amazon.com/cli/latest/reference/s3/presign.html) makes a share link lasting up to 7 days.
- **Resume can be added.** Downloads can continue with `--range` on [`get-object`](https://docs.aws.amazon.com/cli/latest/reference/s3api/get-object.html). Large uploads can be sent in parts with [`upload-part`](https://docs.aws.amazon.com/cli/latest/reference/s3api/upload-part.html). An abandoned upload leaves parts in the bucket, so the app must cancel it.
- **`rclone` needs care.** Its API can run commands, so treat access to it as full access. The [docs](https://rclone.org/rc/) say a local port is not private; use a Unix socket in a private folder. Passwords in its config are [only obscured](https://rclone.org/commands/rclone_obscure/) unless the user encrypts the file.

### Google Drive and Dropbox

- **Google.** Browsing a whole Drive needs the [restricted `drive` scope](https://developers.google.com/workspace/drive/api/guides/api-specific-auth). A public app then needs [verification](https://support.google.com/cloud/answer/13464321) and a [security assessment](https://support.google.com/cloud/answer/13465431) every year. Personal use and apps with fewer than 100 users [are exempt](https://support.google.com/cloud/answer/13464323), with a warning screen.
- **Evidence that this is a real burden.** Panic [dropped Google Drive](https://blog.panic.com/end-of-the-road-for-google-drive-and-transmit/) from Transmit over these yearly checks. `rclone` says its own shared Google ID [stops working during 2026](https://rclone.org/drive/), so each user must create one.
- **Dropbox.** An app in development can have up to 500 users, but after 50 it has two weeks to [get production approval](https://www.dropbox.com/developers/reference/developer-guide).

Letting `rclone` do the sign-in, with the user's own client ID, avoids all of this for the project.

## Mounting as a Finder disk

| Option | Works without a paid certificate? | macOS 15 | macOS 26 | Notes |
|---|---|---|---|---|
| [FSKit](https://developer.apple.com/documentation/fskit) | **No** | From 15.4, disks only | Adds [URL-based sources](https://developer.apple.com/documentation/fskit/fsgenericurlresource), which suit remote files | Needs a [restricted entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.fskit.fsmodule) |
| [File Provider](https://developer.apple.com/documentation/fileprovider/synchronizing-files-using-file-provider-extensions) | **Unproven** | API available | API available | Synced copies, not a live disk |
| [macFUSE](https://macfuse.github.io/) with SSHFS | Yes, if the user installs it | Kernel extension, or FSKit from 15.4 | Same | Partly closed source |
| [FUSE-T](https://www.fuse-t.org/) | Yes, if the user installs it | NFS or SMB | Also FSKit | Free for personal use only; distributed as a binary |
| [`rclone nfsmount`](https://rclone.org/commands/rclone_nfsmount/) | Yes, by design; not tested | Expected to work | Expected to work | Marked experimental |
| [`rclone serve webdav`](https://rclone.org/commands/rclone_serve_webdav/) with `mount_webdav` | Yes, by design; not tested | Expected to work | Expected to work | Needs a password even on this Mac |

- **FSKit is out.** Apple's [capability table](https://developer.apple.com/help/account/reference/supported-capabilities-macos/) lists the FSKit module for paid accounts and not for free ones. A restricted entitlement must be [authorised by a provisioning profile](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles), which an ad hoc signature does not have.
- **File Provider is a question for a small test.** No restricted entitlement is documented as required. However, the extension must be sandboxed and share an App Group with the app, and macOS 15 checks that group against a team ID or profile, or [asks the user](https://developer.apple.com/forums/thread/721701). A sandboxed extension also could not run `ssh` with the user's config, so the main app would have to do the transfers.
- **macFUSE** has [two backends](https://github.com/macfuse/macfuse/wiki/FUSE-Backends). The kernel one needs a change in Recovery mode; the FSKit one is slower. Its [licence](https://github.com/macfuse/macfuse/blob/HEAD/LICENSE.txt) restricts bundling it with commercial software.
- **`rclone nfsmount`** starts an NFS server on this Mac and mounts it with the system command, so it needs no driver ([source](https://github.com/rclone/rclone/blob/master/cmd/nfsmount/nfsmount.go)). Two risks: the server has [no authentication](https://rclone.org/commands/rclone_serve_nfs/), so other programs on the Mac can reach it, and the `mount_nfs` manual says file access can hang if the server stops, unless `soft` or `intr` is set.

Edit-on-save and dragging files out to Finder cover much of what people mount for, and need none of this.

## Calculator: what Soulver and Numi do

Soulver is now at [version 4](https://documentation.soulver.app/), so its documentation covers more than Soulver 3.

| Feature | Soulver | Numi |
|---|---|---|
| Layout | Text on the left, answers on the right | Same |
| Notes | [Headings, `//` comments, `label:`](https://documentation.soulver.app/) | `# header`, `// comment`, `"comment"`, `label:` |
| Variables | [Several words allowed, global variables, `+=`, rename](https://documentation.soulver.app/documentation/variables) | `v = $20` |
| Line references | [Insert a link to an earlier line](https://documentation.soulver.app/documentation/line-references) | `prev` |
| Totals | [Running total, average, count, median, subtotals](https://documentation.soulver.app/documentation/totals-and-subtotals), [tags](https://documentation.soulver.app/documentation/tags) | `sum`, `total`, `average`, `avg`, up to the first empty line |
| Percentages | ["10% off", "20 is 10% of what"](https://documentation.soulver.app/syntax-reference/percentages) | "5% on", "5% off", "5% of what is", "as a % of" |
| Units | [Wide range, custom units, rates such as $/hour](https://documentation.soulver.app/syntax-reference/units-and-conversions/units) | Wide range, plus CSS px, pt and em |
| Currency | [Over 190 currencies, crypto, past rates, fixed custom rate](https://documentation.soulver.app/syntax-reference/units-and-conversions/currency-reference) | ISO codes, names and signs, crypto |
| Dates and zones | [Date maths, workdays, zones by city or airport](https://documentation.soulver.app/syntax-reference/time/time-zones-and-cities) | `today + 2 weeks`, `2:30 pm HKT in Berlin`, `fromunix` |
| Programmer | Hex, binary, octal, bitwise | Hex, binary, octal, scientific |
| Formatting | [Decimal places, large-number style, currency rounding](https://documentation.soulver.app/documentation/formatting/answer-formatting-options) | Not checked in detail |
| Files | Folders of sheets, iCloud, backups; exports text, CSV, PDF, HTML | Plain-text `.numi` files |
| Launchers and command line | [Alfred, Raycast, Services, URL schemes](https://documentation.soulver.app/documentation/integrations), [`soulver` command](https://github.com/soulverteam/Soulver-CLI) | Alfred workflow and `numi-cli`, without variables, plugins or time zones |
| Quick window | [QuickSoulver](https://documentation.soulver.app/whats-new), with a global hotkey | Not confirmed |

Numi facts come from [its wiki](https://github.com/nikolaeu/numi/wiki).

**The smaller Numi set is the better first target:** answer column, variables, `prev`, `sum` and `average`, percentages, units, currency, dates and time zones, stored as plain text. Subtotals and line links can follow.

## Calculator engine

| Option | Licence | Natural phrases | Units, currency, dates | Cost of using it |
|---|---|---|---|---|
| **Own engine in Swift** | Ours | As many as we write | Own unit table; Foundation for dates and zones | Most work; no dependency |
| [SoulverCore](https://github.com/soulverteam/SoulverCore) | Closed binary | Yes | All | Free for private projects. A public app must ask; a free licence with attribution is possible |
| Numi | [App is closed](https://numi.app/eula.txt) | Good | All | No engine offered. The GitHub repository holds only docs, plugins and the Alfred workflow |
| [libqalculate](https://github.com/Qalculate/libqalculate) | GPL 2 | Not checked in detail | All | C++ with GMP, MPFR and libxml2. Linking brings the app under the GPL |
| [numbat](https://github.com/sharkdp/numbat) | MIT or Apache 2.0 | No, strict syntax by design | All | Rust build and a bridge to Swift |
| [fend](https://github.com/printfn/fend) | MIT | Not checked in detail | Units; exact fractions | Rust build and a bridge to Swift |
| [math.js](https://mathjs.org/docs/datatypes/units.html) in JavaScriptCore | Apache 2.0 | No | Units only | About 650 KB of script. [Needs limits](https://mathjs.org/docs/expressions/security.html) on what it can call |
| [Expression](https://github.com/nicklockwood/Expression) | MIT | No | None | Small, but `Double` only |

- **Why our own.** The hard part is reading phrases such as "20% off $85" and "3 weeks after 5 March". The documentation of the open engines above does not show that as a feature, so we would probably write that layer anyway. None of them was run. What is left is ordinary arithmetic.
- **Use `Decimal`, not `Double`.** [`Decimal`](https://developer.apple.com/documentation/foundation/nsdecimalnumber) keeps 38 digits, so money adds up exactly. Foundation's [`Measurement`](https://developer.apple.com/documentation/foundation/dimension) works in `Double`, so keep our own table of conversion factors and use Foundation for formatting, dates and time zones.
- **Follow the current structure.** A separate target with no interface code, like `SSHConfigKit`, can be tested on its own.

## Rates

All of these need no key and returned an IDR rate when checked.

| Source | Updates | Coverage | Terms | What a request shows |
|---|---|---|---|---|
| **[Frankfurter](https://frankfurter.dev/)** v2 | Daily | 200 codes, including IDR, BTC, ETH, SOL and gold | Commercial use and caching allowed; attribution optional; code is MIT and can be self-hosted | Full table: nothing about which currencies. It says it keeps no request logs; Cloudflare sits in front |
| [European Central Bank](https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml) | About 16:00 CET on working days | 29 currencies with IDR, no crypto | [Free if accurate and the ECB is cited](https://www.ecb.europa.eu/services/using-our-site/disclaimer/html/index.en.html); information only | One fixed file, so nothing about which currencies |
| [ExchangeRate-API, open access](https://www.exchangerate-api.com/docs/free) | Daily | Includes IDR, no BTC | A visible link is required; no redistribution | Base currency |
| [fawazahmed0/exchange-api](https://github.com/fawazahmed0/exchange-api) | Daily | 200+, with crypto | CC0; one-person project | Base currency; served by public CDNs |
| [CoinGecko, no key](https://docs.coingecko.com/docs/keyless-public-api) | Frequent | Crypto priced in IDR and others | Attribution required; not recommended for production; about 5 calls a minute | Which coins, if asked by name |
| [Coinbase](https://docs.cdp.coinbase.com/coinbase-app/track-apis/exchange-rates) | Not confirmed | Currencies and crypto | Terms not confirmed | Base currency |

- **Every request shows the user's IP address and the time.** It must never include what the user typed or any amount.
- **Frankfurter blends several central banks.** Its USD to IDR rate was 18,429, and Bank Indonesia's own rate, listed in the same reply, was 18,442. That is fine for estimates. The app should show the source and date, and let the user set a fixed rate.
- **Crypto there is a daily figure,** not a live price.
- **Keeping the README promise.** Either run the system `curl`, the same way the app runs `aws`, or change the README wording. Both should be off until the user turns rates on.

## Decided since

- No paid Apple Developer account. A Finder disk is at most a later experiment with `rclone nfsmount`.
- Google Drive and Dropbox only through an `rclone` that the user installs. FTP and WebDAV stay out.
- Built for 1.14 with one `rclone` command for each request, and one for many files between the Mac and a drive. Its remote-control API was not used, because access to it is full access. `rclone` 1.76.1 itself says its shared Google ID "will be heavily rate limited from 1st April 2027" ([source](https://github.com/rclone/rclone/blob/v1.76.1/lib/oauthutil/oauthutil.go)), while its [Drive page](https://rclone.org/drive/) still says that it stops working during 2026. An ID of one's own is therefore recommended, not required.
- The calculator starts without currency, units, dates and time zones, so it needs no rates.
- Its sheets are plain text files in a folder the user picks. It gets a small window on a global shortcut (built for 1.11, with its own engine on `Decimal`). The shortcut goes through Carbon's `RegisterEventHotKey`, which needs no permission.
- `ssh -s host sftp` works on real servers, through `cloudflared`, a jump host and Google's IAP tunnel (tested for 1.8).
- S3 goes through `aws s3api`, one short command for each request. An upload in parts goes on after a break, because the app remembers its ID (built for 1.9, tested against a local stand-in for S3).
- Folder sync goes one way, compares size and time, and always shows a preview.
- Snippets are Markdown files in a folder the user picks, one for each snippet (built for 1.10). The import follows [SnippetsLab's documented JSON](https://www.renfei.org/snippets-lab/manual/mac/tips-and-tricks/json-import.html).
- The terminal also runs the user's own shell on the Mac (built for 1.10). Split panes and a window on a global shortcut followed in 1.13.
- The disk usage view (built for 1.12) has rings and a list. [GrandPerspective](https://sourceforge.net/projects/grandperspectiv/) is GPL version 2 and Kitbag is MIT, so only ideas from its public help pages were used: [count hard links once and use the space really taken](https://grandperspectiv.sourceforge.net/HelpDocumentation/HowToExplainSizeDifferences.html). Its code was not read.

## Not verified

- Copying, changing and deleting files in a real Google Drive or Dropbox. The tests run the real `rclone` with a folder of the Mac in place of the drive. Looking around in a real Google Drive works. With the shared client ID, Google refused some of the requests (`rateLimitExceeded`), which 1.14 gave up on after three tries.
- Any mount. `rclone nfsmount`, WebDAV, macFUSE and FUSE-T were not run on macOS 15 or 26.
- Whether an ad hoc signed File Provider extension loads. Apple's documents neither promise nor rule it out.
- Apple forum threads about FSKit and free accounts could not be opened. The FSKit conclusion rests on the capability table and TN3125.
- How the current CloudMounter build mounts without FUSE, and its price.
- Termius's detailed SFTP features.
- Whether Numi has a global hotkey, and its formatting options in detail.
- The price of a commercial SoulverCore licence. None is published.
- Coinbase's terms for this use, and its update frequency. Bank Indonesia's own site could not be reached.
- Phrase handling in libqalculate and fend was not tried.
- The OpenBSD manual site did not respond during the final link check. The same manuals ship with macOS and were read there.
- Smaller Swift maths parsers (DDMathParser, swift-math-parser) were not checked.
