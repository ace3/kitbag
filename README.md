<img src="docs/images/icon.png" width="128" alt="A black kitten looking out of a satchel">

# Kitbag

One native Mac app for everyday work with servers and files: SSH hosts, a terminal, a file browser for servers, S3, Google Drive and Dropbox, folder sync, an encrypted vault, snippets, a calculator and a view of what fills your disk.

It is free and open source, and needs no account. What you make with it stays in ordinary files: your real `~/.ssh/config`, Markdown snippets and text sheets.

![The host list with one host open](docs/images/hosts.png)

| | |
| --- | --- |
| ![A terminal tab split into three panes](docs/images/terminal.png) | ![This Mac and a server side by side](docs/images/files.png) |
| **Terminal** with tabs, split panes and a window over any app | **Files** on servers, in S3 buckets and in cloud drives, next to your Mac |
| ![Three servers with their processor, memory and disk use](docs/images/overview.png) | ![The containers of a server, by project](docs/images/containers.png) |
| **Overview** of your servers at a glance | **Containers** on a server, with logs and a shell |
| ![A sheet with answers next to each line](docs/images/calculator.png) | ![Rings that show what fills a folder](docs/images/disk-usage.png) |
| **Calculator** that you type in like notes | **Disk usage** as rings and as a list |

## What's in it

### Servers

- **Your real SSH config.** Comments, order and spacing stay as they are. You see every changed line before saving, each save makes a backup first, and `ssh` itself checks the result. If a change would also affect other hosts, the app says so.
- **Routes.** Direct, through a jump host, or through Cloudflare (`cloudflared access`). The Auto route goes straight to a server while you are on its network, and the other way when you aren't.
- **Connection test.** It checks each hop, so you see whether the jump host, the host key or the login is the problem.
- **Tunnels.** Open a port of a server on this Mac, such as a database that only the server can reach, or bring one of your ports to the server. Tunnels come back after sleep and network changes.
- **Open ports.** See which programs wait for connections on this Mac or a server, and open one of a server's ports here with a click.
- **Overview.** See how busy your servers are, how full their disks are and which services failed. Nothing has to be installed on them.
- **Containers.** List a server's Docker or Podman containers, follow their logs, open a shell, and start, stop or restart them.
- **One command, several hosts.** Check it on one host first, then run it on all. Hosts with the same answer are shown together.
- **Tailscale.** Pick computers from your network's list, and they become ordinary hosts.
- **Google Cloud machines.** Pick one from the list of your installed `gcloud`, and it becomes an ordinary host, also through Google's tunnel.
- **Also:** known hosts, key files, a history for each host, a list of Cloudflare tunnels, and a Doctor that finds common config mistakes.

### Terminal

- **Servers and your own shell** in tabs and split panes. **Connect** can also open iTerm or Terminal instead.
- **A window over any app.** A shortcut you choose brings a terminal down from the top of the screen, and hides it again. What runs in it goes on.
- **Notifications** when a program asks for one while you look at something else. A click takes you to its tab.
- **Sessions that survive.** Keep one in tmux or screen on the server, and rejoin it after the connection drops.
- **No stuck connections.** A connection ends by itself when the server stops answering, and **Disconnect** ends one right away. The tab stays, ready to reconnect.

### Files

- **Servers.** Browse a server next to your Mac and copy both ways over SFTP, through the same routes and keys as `ssh`. Copies can pause, and go on after a lost connection. Edit a server's file in your own editor; each save goes back. You always see what is running.
- **S3 buckets.** Amazon S3 and services that work like it, such as Backblaze B2, Cloudflare R2 or MinIO. Sign in with a profile of the `aws` command or an access key from the vault. A file can get a link that runs out.
- **Google Drive and Dropbox.** Through [rclone](https://rclone.org/), a free command you install. It signs in with your browser and keeps the sign-in itself.
- **Connections.** One page to change, rename or delete your drives and buckets.
- **Folder sync.** Make a folder on a Mac, server, bucket or cloud drive like another one. You see every copy, replacement and deletion first, and can leave out any of them.
- **Disk usage.** See what fills a disk or a folder, and move what you don't need to the Trash.

### Vault

- **SSH keys** in one encrypted file. Unlocking it lends them to macOS's `ssh-agent`, so they work in every program. The vault can sync through Dropbox, iCloud Drive or an S3 bucket.
- **Passwords** with one-time codes, custom fields and a generator. A Chrome extension fills them when you click it, and does nothing otherwise, so it can run next to another password manager. Imports CSV files from other password managers.
- **Secrets** such as tokens, as JSON at paths like `myapp/staging/db`, with their last 10 versions. Imports `.env` files, JSON, and what HashiCorp Vault's `vault kv get -format=json` prints.
- **AI agents (experimental).** Claude Code, Codex and other MCP agents can run commands with secrets they never see, and on servers without getting a key. You choose what they know about, and approve each use with Touch ID. Off by default.

### Snippets and calculator

- **Snippets.** Commands and code as Markdown files in a folder you choose, with tags, search and colors. Put one at the prompt of an open terminal with a click, after filling in the parts that change, or type its abbreviation, in other apps too if you turn that on. Imports from SnippetsLab.
- **Calculator.** Type sums as notes, with the answer next to each line: names, totals, percentages, rounding, units and currencies, and words it doesn't know left out, as in Soulver. A line can use the answer of another line, and the sheet shows its total. You choose how many decimals answers show, and you can bring your sheets from Soulver 3. Sheets are text files in a folder you choose, and a shortcut opens a small calculator over any app.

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

**[Read the guide](docs/GUIDE.md)** for how each part works, the settings, all keyboard shortcuts, and what to do if something goes wrong.

## Privacy

The app has no analytics and no update check. It makes no network requests itself; it runs tools you already have: `ssh`, `ssh-keygen`, `ssh-add`, `cloudflared`, `aws` for S3 buckets and vault sync, `rclone` for Google Drive and Dropbox, and `gcloud` for Google Cloud machines. Its terminal runs your own shell and whatever you start there. Vault sync uploads only the encrypted file.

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
