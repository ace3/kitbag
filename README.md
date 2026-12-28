<img src="docs/images/icon.png" width="128" alt="A black kitten looking out of a satchel">

# Kitbag

A native Mac app for `~/.ssh/config`. It edits your hosts, connects to them, shows where a connection fails, and keeps your private keys, passwords and other secrets in an encrypted vault.

![The host list with one host open](docs/images/hosts.png)

- **Edits your real config.** Comments, order and spacing stay as they are. You see every changed line before saving, and each save makes a backup first.
- **Checks edits with `ssh` itself.** If a change would also affect other hosts, the app says so before you save.
- **Knows routes.** Direct, through a jump host, or through Cloudflare (`cloudflared access`). The Auto route goes straight to a server while you are on its network, and the other way when you aren't.
- **Tests each hop.** You see whether the jump host, the host key or the login is the problem.
- **Built-in terminal.** Connect in tabs inside the app, or in iTerm or Terminal. Tabs can also run your own shell on this Mac. It can keep a session in tmux or screen on the server and rejoin it after the connection drops.
- **Files.** Browse a server next to your Mac and copy files and folders both ways over SFTP, through the same routes and keys as `ssh`. Copies can pause and go on after a lost connection. Edit a server's file in your own editor; each save goes back.
- **S3 buckets.** The same page opens buckets on Amazon S3, and on services that work like it. Use a profile of the `aws` command, or keep the access key in the vault. Large uploads can go on after a break, and a file can get a link that runs out.
- **Folder sync.** Make a folder on a Mac, server or bucket like another one. You see every copy, replacement and deletion first, and can leave out any of them.
- **Snippets.** Keep commands and code as Markdown files in a folder you choose, with tags, search and colors. Put one at the prompt of an open terminal with a click, after filling in the parts that change. Imports from SnippetsLab.
- **Calculator.** Type sums as notes, with the answer next to each line: names, totals, percentages, and `prev` for the line above. Sheets are text files in a folder you choose, and a shortcut opens a small calculator over any app.
- **Disk usage.** See what fills a disk or a folder, as rings and as a list, and move what you don't need to the Trash.
- **Google Cloud machines.** Pick one from the list of your installed `gcloud`, and it becomes an ordinary host, also through Google's tunnel.
- **Encrypted key vault.** Private keys live in one encrypted file. Unlocking it lends them to macOS's `ssh-agent`, so they work in every program. It can sync through Dropbox, iCloud Drive or an S3 bucket.
- **Secrets.** The same vault keeps passwords, tokens and other values as JSON, at paths such as `myapp/staging/db`, with their last 10 versions. It imports `.env` files, JSON, and what HashiCorp Vault's `vault kv get -format=json` prints.
- **Passwords.** Logins with one-time codes, custom fields and a password generator, in the same vault. A Chrome extension fills them when you click it, and does nothing otherwise, so it can run next to 1Password or LastPass. Imports CSV files from other password managers.
- **AI agents (experimental).** Claude Code, Codex and other MCP agents can run commands with secrets they never see, and on servers without getting a key. You choose what they know about, and approve each use with Touch ID. Off by default.
- **Also:** known hosts, key files, port forwarding, a history for each host, a list of Cloudflare tunnels, and a Doctor that finds common config mistakes.

## Install

Kitbag was called SSH Editor before version 1.7. If you used that, see [Move from SSH Editor](docs/GUIDE.md#move-from-ssh-editor).

Needs macOS 15 or later, on Apple silicon or Intel.

1. Download `Kitbag.zip` from the [latest release](https://github.com/ace3/kitbag/releases/latest) and unzip it.
2. Move **Kitbag** to your Applications folder and open it.
3. macOS blocks it the first time, because the app isn't notarized by Apple. Open **System Settings › Privacy & Security**, scroll down, and click **Open Anyway** next to Kitbag.

If you would rather not allow that, [build it yourself](#build-it-yourself).

To check the download, put `Kitbag.zip.sha256` in the same folder and run:

```bash
shasum -a 256 -c Kitbag.zip.sha256
```

## Guide

**[Read the guide](docs/GUIDE.md)** for hosts, routes, connection tests, the terminal, files, snippets, the calculator, disk usage, the key vault, secrets, passwords, AI agents and sync.

## Privacy

The app has no analytics and no update check. It makes no network requests itself; it runs tools you already have: `ssh`, `ssh-keygen`, `ssh-add`, `cloudflared`, `aws` for S3 buckets and vault sync, and `gcloud` for Google Cloud machines. Its terminal runs your own shell and whatever you start there. Vault sync uploads only the encrypted file.

The vault's code hasn't had an independent security review. How it encrypts is described in [the guide](docs/GUIDE.md#how-the-vault-is-encrypted).

## Build it yourself

Needs Xcode 26. The build downloads one library, [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm).

```bash
git clone https://github.com/ace3/kitbag.git
```

```bash
cd kitbag && ./build.sh --install
```

This puts the app in `~/Applications`. Run the tests with `swift test`. They use temporary folders and invented hosts, and never touch your `~/.ssh`.

## Credits

The interface is adapted from [OpenBoard](https://github.com/igorsyrbu/openboard) (MIT), and the terminal is [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT); see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Groups are saved in the same format as [SSH Config Editor](https://www.hejki.org/ssheditor/), so configs from that app keep their groups. Kitbag isn't affiliated with either project.

## License

[MIT](LICENSE)
