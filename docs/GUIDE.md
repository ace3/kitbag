# Kitbag guide

- [First start](#first-start)
- [Move from SSH Editor](#move-from-ssh-editor)
- [Edit a host](#edit-a-host)
- [Save, undo and restore](#save-undo-and-restore)
- [Choose how a host connects](#choose-how-a-host-connects)
- [Connect and test](#connect-and-test)
- [Use the built-in terminal](#use-the-built-in-terminal)
- [Copy and edit files on a server](#copy-and-edit-files-on-a-server)
- [See how your servers are doing](#see-how-your-servers-are-doing)
- [Manage containers on a server](#manage-containers-on-a-server)
- [Run a command on several hosts](#run-a-command-on-several-hosts)
- [Open a server's ports on this Mac](#open-a-servers-ports-on-this-mac)
- [Open an S3 bucket](#open-an-s3-bucket)
- [Open Google Drive or Dropbox](#open-google-drive-or-dropbox)
- [Change or delete a connection](#change-or-delete-a-connection)
- [Sync two folders](#sync-two-folders)
- [Keep commands and code as snippets](#keep-commands-and-code-as-snippets)
- [Calculate](#calculate)
- [See what fills your disk](#see-what-fills-your-disk)
- [Add a Google Cloud machine](#add-a-google-cloud-machine)
- [Add hosts from Tailscale](#add-hosts-from-tailscale)
- [Move your keys into the vault](#move-your-keys-into-the-vault)
- [Keep secrets in the vault](#keep-secrets-in-the-vault)
- [Keep passwords in the vault](#keep-passwords-in-the-vault)
- [Fill logins in Chrome](#fill-logins-in-chrome)
- [Let AI agents use secrets and servers](#let-ai-agents-use-secrets-and-servers)
- [Sync the vault](#sync-the-vault)
- [How the vault is encrypted](#how-the-vault-is-encrypted)
- [Other pages](#other-pages)
- [Settings](#settings)
- [Keyboard shortcuts](#keyboard-shortcuts)
- [If something goes wrong](#if-something-goes-wrong)

## First start

Kitbag opens `~/.ssh/config` and every file it includes. There is nothing to import. It changes nothing until you save.

The sidebar sorts the pages into **Servers**, **Storage**, **Security** and **Tools**. Click a title to fold its pages away, and again to bring them back.

Top-level groups are at the bottom of the sidebar. Click one, or swipe the sidebar, to switch. Hosts without a group are under **Ungrouped**. Press ⌘K to search all hosts.

If SSH Config Editor is open too, quit it. Otherwise it may write its older copy over your changes.

## Move from SSH Editor

Kitbag is the new name of SSH Editor, from version 1.7 on. It is a separate app to macOS, so both can be installed.

1. Quit SSH Editor, also in the menu bar.
2. Open Kitbag. It copies your vault, backups, settings and the agents' log, and leaves the originals alone.
3. Unlock the vault once and check that everything is there.

Then, if you use them:

- **Vault sync with a folder:** update all your Macs. Kitbag writes `Kitbag Vault.json`. It still takes in changes from `SSH Editor Vault.json`, but a Mac with SSH Editor doesn't see changes made in Kitbag. When all Macs have Kitbag, delete the old file.
- **Vault sync with S3:** nothing to do. The file keeps the name you gave it.
- **Chrome:** open **Passwords › Fill in Chrome…** and load the extension from its new folder.
- **AI agents:** remove the old entry with `claude mcp remove --scope user ssh-editor` or `codex mcp remove ssh-editor`, then [set up Kitbag](#set-it-up).
- **Terminal:** macOS asks again whether the app may control iTerm or Terminal.

To clean up, move SSH Editor and `~/Library/Application Support/SSH Editor` to the Trash. **That folder still has your vault as it was.** If you change the master password, the old copy keeps opening with the old one.

## Edit a host

Click a host to open its panel:

| Tab | What it shows |
| --- | --- |
| Settings | Address, user, port, group, route, keys, port forwarding and other options |
| Test | A check of each step on the way to the host |
| File | The host's lines in the config file, which you can edit as text |
| History | Earlier versions of the host, from your backups |
| All | Every option ssh uses for the host, and where each one is set |

Press ⌘N for a new host. The **…** menu duplicates, moves, turns off or deletes a host.

Gray values come from ssh's defaults or from another part of your config, such as `Host *`.

## Save, undo and restore

Edits collect until you save them, so you can change several hosts at once. Undo with ⌘Z.

1. Press ⌘S or click **Review and Save…**.
2. Check the changed lines, and the list of hosts whose settings change.
3. Click **Save**.

Each save first copies your files to `~/Library/Application Support/Kitbag/Backups`. To go back, choose **File › Restore a Backup…**, or open one host's **History** tab.

If your config has a `Match exec` line, ssh has to run its command to work out your settings. The app shows you the command and asks once before allowing that.

## Choose how a host connects

Under **Route** in the host's settings:

- **Direct** connects straight to the address.
- **Through a Host** goes through another host first (`ProxyJump`).
- **Cloudflare** goes through Cloudflare with `cloudflared access`. Install it with `brew install cloudflared`. If the server needs a Cloudflare sign-in, run a test on the **Test** tab; it then shows a **Sign In…** button.

**Auto route** is for a server that is on your own network at home and reached another way elsewhere. Enter its local address. ssh then checks for up to a second whether that address answers, and otherwise uses the normal route. It is a standard `Match` rule in your config, so it works in every program that uses ssh.

Some servers block an address for a short time after many connections that never log in. The Auto route's check counts as one, so avoid opening many connections within a few seconds.

## Connect and test

**Connect** (⌘O) opens a tab in iTerm or Terminal and runs `ssh <host>`. macOS asks once for permission. To connect inside Kitbag instead, see [the built-in terminal](#use-the-built-in-terminal).

**Test** signs in to each host on the way and leaves again. It never accepts a new host key; for a new server, connect once in the terminal and compare the fingerprint.

![A passed connection test](images/test.png)

## Use the built-in terminal

Choose **Open in Kitbag** in a host's **…** menu, or press ⇧⌘O. The connection opens in a tab on the **Terminal** page. To make **Connect** always do this, choose **Kitbag** under **Settings › Terminal › Connect in**.

It runs the same `ssh` with the same config, so routes, keys and questions such as a new host key work as in any terminal. Connections stay open while you use other pages. Quitting closes them.

**Tabs on this Mac.** Click **+** above the terminal, or press ⌥⌘T, for a tab with your own shell. It starts in the folder of the open tab if that one is on this Mac too. ⌘T opens another tab like the one you see. The tab shows its folder and the program that runs in it, and closing asks first only while one does. When a program there wants to reach something that macOS protects, such as your Documents folder, macOS asks for Kitbag.

![A tab split into three panes](images/terminal.png)

**Split a tab.** Press ⌘D for a pane on the right or ⇧⌘D for one below, or use the buttons above the terminal. On this Mac, the new pane starts in the same folder. Next to a server, it opens a second connection to that server. Click a pane to type in it, or go there with ⌃⌘ and an arrow key. Drag the line between two panes to change their size, and double-click it to make them equal. ⌘W closes only the pane you are in; the **✕** on the tab closes all of them. Either way, the app asks first if something is still running.

**A terminal over any app.** Under **Settings › Terminal › Terminal window over any app**, click the shortcut field and press the keys you want. From then on, they bring a terminal down from the top of the screen, whichever app you are in, and hide it again. What runs in it goes on while it's hidden. It has its own tabs and panes, and the same keys work in it. Drag its lower edge to change its height. It also hides when you go to another window, unless you turn that off. While a shortcut is set, Kitbag stays in the menu bar after you close its main window.

**Snippets.** Click **Snippets** above the terminal, or press ⇧⌘K, to put a saved command at the prompt. See [snippets](#keep-commands-and-code-as-snippets).

**Keep a session with tmux or screen.** In the host's settings, set **Keep the session in** to `tmux` or `screen` and give the session a name. Connecting then joins that session, or starts it. If the connection drops, click **Reconnect** and go on where you were. The program has to be installed on the server. This is a setting of Kitbag, not part of your SSH config.

**When a connection is stuck.** If the network goes away, `ssh` can wait for the server without end, and the terminal takes no keys. A connection that Kitbag opens therefore asks the server every 15 seconds whether it is still there, and ends after about 45 seconds without an answer. The tab stays with what it showed, and **Reconnect** opens it again. If your config sets `ServerAliveInterval` for the host, that value counts instead. Turn this off under **Settings › Terminal**.

To end one right away, click **Disconnect** above the terminal (the crossed-out bolt), or press ⌃⌘. and confirm. This also works when nothing else does. In a tab on this Mac the same button is **Stop Program**: it ends the program in front, such as an `ssh` you typed yourself, and leaves the shell at its prompt. Kitbag can't end an `ssh` you typed yourself after a silence, because it didn't start it. For that, add `ServerAliveInterval 15` to the host, or to `Host *`.

**Notifications.** Some programs tell the terminal when they are done or need an answer. Kitbag shows that as a notification while you look at something else, and puts an orange dot on the tab. Click the notification to go there. macOS asks once whether Kitbag may show them. To tell yourself when a long command is done, add a line like this one to it:

```bash
make; printf '\e]9;The build is done\a'
```

The first line of a notification is always the host's name, because a server decides what the rest says. After five in a minute from one terminal, only the dot is left. Turn them off for this Mac or for servers under **Settings › Terminal**.

tmux drops notifications. To get them from there, put `set -g allow-passthrough on` in its settings. The program must also know that it runs in tmux and wrap its message for it.

**Keys that ask before each use** work here, after Touch ID. For such a connection, agent forwarding and shared connections are off, so nothing else can use the key.

**What a server can do.** Programs there can put text on your clipboard, which tmux uses to copy. You can turn that off in the settings. They can never read your clipboard, and only web links open with a ⌘-click.

## Copy and edit files on a server

Choose **Browse Files** in a host's **…** menu, or press ⇧⌘B. The **Files** page (⌥⌘F) shows this Mac on the left and the server on the right. The button above each side can show any other host, so you can also copy from one server to another.

![This Mac and a server side by side](images/files.png)

- **Move around:** double-click a folder to open it, and **..** at the top of the list to leave it. The arrows next to the path go back, forward and up; so do ⌘[, ⌘] and ⌘↑. You can also click the path and type another one.
- **Copy:** select files or folders and click the arrow above them, or drag them to the other side. Files from the Finder can be dropped here too. Dragging from a server to the Finder doesn't work; drag to the Mac side instead.
- **If a file is already there,** the app asks whether to replace it, skip it or cancel. Nothing is replaced before you answer.
- **Copies** appear at the bottom, under **Activity**. You can pause and resume them. If the connection breaks, click the arrow in its row; the copy goes on from where it stopped. A file gets its real name only once it is complete. Until then it is called something like `.photo.jpg.kitbag-1a2b3c4d5e6f7a8b`.
- **Links** to files are copied as the files they lead to. Links to folders are left out, and the transfer says so.

**Edit:** double-click a file on a server. A copy opens in your text editor, and each time you save, it goes back to the server. If someone else changed the server's file meanwhile, the app asks before it replaces it. Choose the editor under **…** › **Edit With**. The app always uses that editor, never the program a file asks for, because a file from a server could be made to run something. Files over 50 MB have to be copied instead.

**Other actions** are in the menu you get with a right click: rename, permissions, copy the path, delete. On this Mac, deleting moves to the Trash. A server has no Trash, so the app asks first and then deletes for good.

**What is running:** a light moves along the top of a side while something happens there. Files that are being deleted or renamed show a spinner instead of their icon. Whatever takes longer than a moment also gets a row under **Activity**, with the time so far. The number next to **Files** in the sidebar counts what is running, so you can look at another page meanwhile. The **×** in the row stops a deletion. What is deleted by then stays deleted. If you quit while something runs, the app asks first.

It needs a server that offers SFTP, which nearly all SSH servers do, and a login with a key. It can't ask for a password or accept a new host key, so connect to a new server once in the terminal first. A key set to **Ask before each use** needs one approval per connection. Connections close when neither side shows the server, or after 15 minutes without use.

AI agents can't use this page.

## See how your servers are doing

The **Overview** page shows how busy your servers are, how full their disks are, and what needs a look. Click **+** to choose servers, or choose **Show Overview** in a host's **…** menu.

![Three servers with their processor, memory and disk use](images/overview.png)

Click a server for more: memory, swap, load, every disk, failed services with their log, and the busiest programs.

Something turns orange when:

- a disk or the memory is at least 90% full,
- a service has failed,
- the server had far more to do than its processors manage, for the last five minutes, or
- Debian or Ubuntu wants a restart after an update.

Good to know:

- **Nothing is installed or changed on the server.** Kitbag signs in with `ssh` and reads what the system says about itself.
- **It only looks while you do.** The numbers renew every few seconds while the page is in sight. Two minutes after you leave it, the connections close. It sends no alarms.
- **Systems:** Linux and macOS. FreeBSD shows less. Failed services need systemd, which most Linux servers use. Network drives are left out.
- **When it needs you:** for a key set to **Ask before each use**, an expired Cloudflare sign-in or a locked vault, the server shows a button.

It needs a login with a key and a known host key, so connect to a new server once in the terminal first. AI agents can't use this page.

## Manage containers on a server

Open a server on the **Overview** page and choose **Containers**. Kitbag uses the `docker` or `podman` command on the server, so this Mac needs neither.

![The containers of a server, by project](images/containers.png)

- **Logs** opens a terminal tab with the last 200 lines and everything new.
- **…** › **Open a Shell** opens a terminal inside the container. A few images have no shell.
- **…** › **Start**, **Stop** and **Restart** ask first.

Containers from Docker Compose are grouped by project. An orange dot means that a container fails its own health check, or keeps restarting.

If Kitbag says that your user may not use Docker, the server's administrator has to allow it. Access to Docker is as powerful as root on that server, so Kitbag doesn't change this for you. Podman only shows the containers of the user you sign in as.

## Run a command on several hosts

On the **Overview** page, choose **Run a Command**. Pick hosts on the left, type the command and click **Run on … Hosts…**. Kitbag shows the exact command and every host once more before anything runs. **Try on One First…** runs it only on the first one.

Hosts with the same answer are shown together, and those with a problem come first.

- **No questions.** The command can't ask for anything, such as a password for `sudo`.
- **A few at a time.** Kitbag runs it on five hosts at once, and on two at once behind the same jump host.
- **Stop** ends the connections. A command that already started may go on running on the server.
- **Keys** set to **Ask before each use** are approved once for all chosen hosts.
- Kitbag keeps the first 200 KB of each answer, and waits up to an hour. It doesn't save commands or answers.

## Open a server's ports on this Mac

A tunnel makes a port of a server available on this Mac. Use one for a database or an admin page that only the server itself can reach. The connection goes through `ssh`, with the same routes and keys as everything else.

![The Tunnels page with two open tunnels](images/tunnels.png)

**From the list of open ports:** choose **Show Open Ports** in a host's **…** menu. Next to the port you want, click **Open on This Mac**. The tunnel gets the same number here if that is free, or the next free one.

**By hand:** on the **Tunnels** page (⌘7), click **+**. There are three kinds:

| Kind | What it does |
| --- | --- |
| To the Server | Opens a port on this Mac that leads to an address the server can reach. `localhost` is the server itself. |
| From the Server | Opens a port on the server that leads to an address this Mac can reach. |
| SOCKS Proxy | Opens a proxy on this Mac. A program that uses it reaches everything the server can. |

**From your SSH config:** `LocalForward`, `RemoteForward` and `DynamicForward` lines of a host show up on the page by themselves, turned off. Lines in a section for every host, such as `Host *`, and forwards of socket files don't.

- **How long a tunnel stays:** until you turn it off or quit Kitbag. While one is on, Kitbag stays in the menu bar when you close its window. Turn on **Start With Kitbag** in the **…** menu to get it back at the next start. One that you made here and that doesn't start with Kitbag is gone after you quit. To keep it, choose **Add to SSH Config…**.
- **If the connection breaks,** such as after sleep or on another network, Kitbag notices within about half a minute and connects again by itself.
- **When it needs you:** a key set to **Ask before each use**, an expired Cloudflare sign-in, or a key in the locked vault. The page then shows a button, or opens the tunnel when you unlock the vault. Kitbag never opens the browser by itself.
- **If the port is taken,** Kitbag names the program that uses it and offers another port. It never stops the program.
- **Who can use it:** only programs on this Mac. If your config opens a port to your network, with an address such as `*` or with `GatewayPorts yes`, the page warns you.
- **"The server couldn't get there"** means that the tunnel works, but nothing answers where it leads.

It needs a login with a key and a known host key, so connect to a new server once in the terminal first. While a tunnel from your config is open, `ssh` in a terminal may say that it can't open the same port. That does no harm, unless your config sets `ExitOnForwardFailure`.

**Open Ports** also lists the programs on this Mac that wait for connections. On a Linux server you only see the names of your own programs. The rest say **Another user's program**. The list shows TCP ports, and looking changes nothing.

AI agents can't use this page.

## Open an S3 bucket

You need the `aws` command (`brew install awscli`). It works with Amazon S3 and with services like it, such as Cloudflare R2, Backblaze B2 or MinIO.

1. On the **Files** page, click the button above either side and choose **Add an S3 Bucket…**.
2. Choose how to sign in:
   - **AWS Profile:** one that `aws configure` or `aws configure sso` made. Kitbag never sees its credentials.
   - **Access Key:** the key goes into the vault, as a secret under `s3/`. The vault has to be unlocked to open the bucket.
3. Enter the bucket, or leave it empty to see all buckets of the account. For a service other than Amazon's, enter its address (`https://…`) and the region it asks for.
4. Click **Test** to see whether it works. This only signs in and looks; nothing is saved or changed. A key you have just typed can be tested before the vault is unlocked.
5. Click **Add**. If you didn't test it, the app tries it now and tells you if something is wrong.

Copying, pausing, editing and deleting work as on a server. A few things are different in a bucket:

- **Folders** are only the first part of the files' names. An empty folder that you copy doesn't arrive, and a folder disappears with its last file.
- **Renaming** copies the files inside the bucket and then deletes the old ones, so a large folder takes a while. Files over 5 GB can't be renamed.
- **The time of a file** is when it was uploaded. The service sets it.
- **Deleting** can't be undone, unless the bucket keeps old versions.
- **An unfinished upload** isn't visible in the bucket, but the service keeps the parts and may charge for them. Resume it, or cancel it to remove them. Parts that nobody went on with for a week are removed the next time you open the bucket.

**Share a file:** right-click it and choose **Copy Link**, for an hour, a day or 7 days. Anyone who has the link can download the file until then. It can't be taken back, except by deleting the file or the access key. With a profile that signs in for a limited time, such as single sign-on, the link ends when that sign-in does.

To change, rename or delete it, see [Change or delete a connection](#change-or-delete-a-connection).

AI agents can't use buckets, and can't read the key unless you share the secret with them.

## Open Google Drive or Dropbox

You need the `rclone` command (`brew install rclone`). It signs in and moves the files. Kitbag only starts it.

![The Files page with a Google Drive on the right](images/cloud-drive.png)

1. On the **Files** page, click the button above either side and choose **Add Google Drive or Dropbox…**.
2. Pick the service and give the drive a name.
3. For Google Drive, enter a client ID and its secret. You can leave them empty, but see below.
4. Click **Sign In…** and finish in your browser. The drive then opens.

Drives you already set up with `rclone config` are in the menu without this. Kitbag shows those of the types Google Drive and Dropbox.

**Your own Google client ID.** Without one, rclone uses an ID that it shares with everybody. Google often refuses its requests, because it gets too many. Kitbag then tries again for about half a minute before it tells you. rclone also says that this ID will be very slow from April 2027. [rclone's instructions](https://rclone.org/drive/#making-your-own-client-id) show how to make your own for free. Publish the app there, as they say: Google ends the sign-in of an unpublished one after 7 days. If that happens, choose **Sign In Again…**. To add an ID to a drive you have already, click **Edit…** next to it on the **Connections** page.

Copying, editing and deleting work as on a server. A few things are different:

- **Deleting** a file moves it to the trash of Google Drive, which keeps it for 30 days. Dropbox lets you restore it on its website for 30 days or longer, depending on your plan.
- **Google documents** have no size. They are copied to your Mac as Office files, such as `.docx`. You can't edit them here, or replace one with a file.
- **Files with the same name.** Google Drive allows several in one folder. Kitbag shows only the first, and a sync leaves all of them alone.
- **Uploads** start again after a pause, for the files that weren't complete. Large downloads go on where they stopped.
- **Permissions and owners** don't exist there.

**Where the sign-in is.** rclone keeps it in `~/.config/rclone/rclone.conf`, readable for your user but not encrypted. Kitbag never reads that file. The client ID and secret pass through Kitbag once, when you add the drive or change its ID. While you sign in, they are visible in this Mac's list of running programs. If you protected rclone's settings with a password, Kitbag can't open them.

AI agents can't use cloud drives.

## Change or delete a connection

The **Connections** page (⌥⌘K) lists your cloud drives and buckets. Servers are on the **Hosts** page.

![The Connections page with a Google Drive and a Dropbox](images/connections.png)

- **Open** shows it on the Files page.
- **Edit…** changes the name, and for Google Drive the client ID. A new ID needs a new sign-in. The drive stays as it is until that worked. For a bucket, it opens all settings.
- **Rename…**, **Sign In Again…** and **Delete…** are in the **…** menu.

Deleting a connection never deletes files. A bucket's key stays in the vault. For a cloud drive, the sign-in is removed from rclone's settings, so other programs that use rclone lose the drive too. To end rclone's access completely, also remove it in the settings of your Google or Dropbox account.

A drive can't be renamed or deleted while its files are being copied or edited. A drive whose name is only a number can be renamed with `rclone config`.

## Sync two folders

A sync makes one folder like the other, in one direction. It works between this Mac, servers, buckets and cloud drives.

![What a sync would copy, replace and delete](images/sync.png)

1. Open one folder on each side of the **Files** page.
2. In the **…** menu above the folder to copy from, choose **Sync to …**. The button in the middle switches the direction.
3. Turn on **Delete what is only in …** if the other folder should lose what the first one doesn't have. It is off at first.
4. Under **Leave out**, enter names that should be neither copied nor deleted, with spaces between them: `node_modules *.log build/cache`.
5. Click **Compare**. Nothing has changed yet. Uncheck what you don't want.
6. Click **Sync**. If something will be deleted, the app shows what and asks once more.

**What counts as different:** another size, or a newer file in the first folder. A file with the same size and an older time counts as the same. If the other folder's version is newer, it is marked and not checked, so you don't lose work by accident.

**Safeguards:**

- Files are deleted last, and only if everything else was copied.
- A file that changed after the preview isn't deleted.
- If the first folder is empty, a sync with deleting stops, because that is usually a wrong folder or a disk that isn't connected.
- Links to folders, and folders you may not open, are left alone on both sides.
- On this Mac, deleted files go to the Trash.

## Keep commands and code as snippets

The **Snippets** page (⌥⌘S) keeps commands and code in a folder you choose. Each snippet is one Markdown file, and folders on the page are folders on the disk. You can edit them in any other app, keep them in git, or put the folder in Dropbox or iCloud Drive.

**They aren't encrypted.** Passwords and tokens belong on the [Secrets](#keep-secrets-in-the-vault) page.

![A snippet with two parts and the abbreviation flog;](images/snippets.png)

- **Changes are saved as you type.** If another app changes the same file meanwhile, both versions are kept, yours with a number after its name.
- **Parts:** a snippet can have several blocks of code, each with a title, a note and a language. Choose **Add Part** in the **…** menu.
- **Find:** the filter looks at titles, tags, notes and code. `#nginx` shows only snippets with that tag. ⌘K finds snippets too.
- **…** next to the title also pins a snippet to the top, moves it to another folder, duplicates it, or moves it to the Trash.

**Use one in a terminal.** On the **Terminal** page, click **Snippets**, type a few letters and press Return. The command appears at the prompt, and you press Return to run it. ⌘Return, or the play button, runs it right away. From the Snippets page, **Send to Terminal…** does the same for any open tab, or opens a new one first.

**Parts that change.** Write `{{name}}` where something should be filled in, or `{{port:8080}}` to suggest a value. `__NAME__`, as in Dash, works too. The app asks for them before it copies or sends the snippet, and shows the result. `host`, `alias`, `user` and `port`, in small letters or capitals, are filled in from the host you send it to. Values go in exactly as typed, without quotes around them. `{{ name }}` with spaces stays as it is, because Helm, Ansible and others use it. Some languages have names like `__FILE__` of their own: in C, C++, Objective-C, Perl, PHP and Ruby only `{{name}}` works, and in JavaScript, Markdown, Python and TypeScript `__NAME__` has to be in capitals.

**Type an abbreviation.** Give a snippet one below its tags, such as `gssh;`. Type it in a terminal in Kitbag, and the code takes its place as soon as you type the last character. If parts have to be filled in, the app asks for them first. You still press Return to run it. End abbreviations with a sign like `;` or a backtick, so they don't come up in ordinary words. A snippet with several parts gives its first code. As in Dash, the title can be the abbreviation too: leave the field empty and use a title without spaces that ends in `;` or a backtick.

**In other apps too.** Turn on **Settings › Snippets › Expand abbreviations in other apps**, then allow Kitbag under **System Settings › Privacy & Security › Accessibility**. This lets Kitbag see what you type in every app, so it is off until you want it. It looks only at the last 41 characters, keeps them in memory, and never saves or sends them. macOS hides password fields from it. The code is pasted, and what you had copied before is put back a second later. While this is on, Kitbag stays in the menu bar when you close its window. Updates keep the permission. Only when you come from version 1.18 or older, macOS wants it once more: remove Kitbag from that list with the minus button and add it again.

**Several lines.** Most shells hold back pasted lines until you press Return. If one doesn't, each line runs as it arrives, and the app warns you first.

**Import from SnippetsLab.** In SnippetsLab, choose **Library › Export › JSON Document**. Then choose **Import From SnippetsLab…** in the page's **…** menu. Folders, tags, notes, languages and pins come along. Text formatting in notes, attachments, smart groups and what is in its Trash don't.

AI agents can't use this page.

## Calculate

The **Calculator** page (⌥⌘C) is a notepad that works out each line. Click an answer to copy it, or press ⇧⌘C for the line with the cursor.

![A sheet with a list of costs](images/calculator.png)

| Type | To get |
| --- | --- |
| `45 * 7 + 1,200` | Also `(`, `)`, `^` for powers and `mod` for remainders. In words too: `3 plus 4 times 2`, `1,000 divided by 200` |
| `5k`, `2M`, `3 million` | 5,000, 2,000,000 and 3,000,000. Also `B` and `T`, `billion` and `trillion` |
| `Hotel: 3 * 120` | A label. `Hotel` stands for the answer further down |
| `rent = 1,150` | The same, as a name. `rent += 50` changes it from there on |
| `taxi about 25` | 25. Words the calculator doesn't know are left out and shown in gray |
| `350 g × 2`, `5 kg + 250 g`, `2 h 30 min` | 700 g, 5.25 kg and 2.5 h. A number keeps its unit |
| `2 kg in lb`, `90 min in h` | 4.409245 lb and 1.5 h. `to` and `as` work too |
| `$1,200 + $50`, `Rp 45,000 × 3`, `0.12 BTC + 0.11 BTC` | $1,250.00, Rp 135,000.00 and ₿0.23 |
| `1 BTC = 60,000 USD` | What a currency is worth, for the lines below it: `0.5 BTC in USD` is $30,000.00 |
| `prev` | The answer above |
| `line3 * 2` | Twice the answer of the third line. It is shown as that answer in a small box |
| `sum`, `average`, `count` | Of the lines above, up to an empty line, a heading or a line of dashes. `total` and `avg` work too |
| `subtotal` | The lines since the last `subtotal` |
| `total of 3, 4 and 9` | Of the numbers on the line. Also `average of`, `median of`, `count of`, `standard deviation of`, `larger of`, `smaller of` |
| `200 + 10%`, `10% off 200` | 220 and 180 |
| `20 as % of 80`, `20 is 25% of what` | 25% and 80. Also `50 to 75 is what %`, `180 is what % off 200`, `2/3 of 600` |
| `2/10 as fraction`, `20/5 as multiplier` | 1/5 and 4x |
| `1/3 to 2 dp`, `5.5 rounded up` | 0.33 and 6. Also `rounded down`, `37 to nearest 10`, `1234567 as sci` |
| `sqrt(2)`, `round(2.345, 2)` | Also `cbrt`, `abs`, `floor`, `ceil`, `min`, `max`, `ln`, `log`, `log2`, `exp`, `fact`, `gcd`, `lcm`, and `5!` |
| `sin(pi)`, `sin(90 degrees)`, `sind(90)` | Angles are in radians unless you say degrees. Also `cos`, `tan`, `asin`, `acos`, `atan` and `sinh` to `atanh` |
| `square root of 81`, `root 5 of 100`, `log 20 base 4` | The same in words. Also `half of 175`, `midpoint between 150 and 300`, `clamp 26 between 5 and 25` |
| `6 is to 60 as 8 is to what` | 80 |
| `255 in hex`, `0xFF to decimal` | Also `binary` and `octal`, and `&`, `\|`, `xor`, `<<`, `>>` |
| `3 > 2`, `a >= 1 and a < 5` | true or false. Also `==`, `!=` and `or` |
| `if price > 30 then fee = 20% else fee = 5%` | Gives the name one of two values |
| `# Trip`, `// a guess`, `---` | A heading, a comment, and a line that divides |
| `5 "a note" + 3`, `999 (for the phone)`, `7 <-- checked` | Notes inside a line: in quotes, in parentheses that start with a word, and after an arrow |

- **Commas separate thousands, and a dot starts the decimals,** whatever your Mac's region is: `1,234.50`. A comma that can't separate thousands is a decimal comma, so `483,25` is 483.25. `1.500.000` is one and a half million.
- **Loose typing is forgiven.** `20 + 400 +` is 420, `(1 + 2` is 3, and in `total = 3 * 4 = 12` the last part is the answer and the first part its name.
- **Names** can have several words, digits, `_` and `-`: `monthly rent`, `eth-usd`, `2400g`. A name you give wins over a word with a meaning, such as `total` or `x`.
- **Totals leave out** percentages and other totals.
- **Escape finishes a name** that you started to type. Rest the pointer on a name or on a box to see what it stands for.
- A line without a number is a note. A **?** marks a line that the calculator understood but can't answer, such as `1 / 0`; click it to see why at the bottom.
- **Units** are for weight (`mg`, `g`, `kg`, `oz`, `lb`), length (`mm`, `cm`, `m`, `km`, `inch`, `ft`, `yd`, `mi`), time (`ms`, `s`, `min`, `h`, `day`, `week`), data (`bytes`, `KB` to `TB`, `KiB` to `TiB`) and volume (`ml`, `l`). Their full names work too, as in `3 hours`. A unit counts when it comes straight after a number: `5 m` is 5 meters, and `5m` is still 5 million.
- **Currencies** are a sign before the number (`$`, `€`, `£`, `¥`, `₹`, `₿`, `Rp`) or a code after it, such as `USD`, `EUR`, `IDR`, `SGD`, `BTC`, `ETH`, `BNB`, `ADA` or `USDC`. Money always shows at least two decimals.
- **Kitbag doesn't look up what a currency is worth.** Write it on a line, as in `1 USD = 16,000 IDR`. From there on the sheet converts both ways, and through a third currency if it has to. Such a line can also name a currency of your own: `1 COIN = 1.25 USDC`.
- **Units that don't go together give a ?**, with the reason at the bottom: `5 kg + 2 m`, or two currencies when no line says what one is worth in the other.
- Copying an answer copies the number without its unit.
- There are no dates and no time zones.

**Use the answer of another line.** Double-click an answer to put it at the cursor, or press ⌘\\ for the nearest answer above. Only lines above the cursor can be used. In the file it is the word `line` with the line's number, as in `line3`. When you add or remove lines, Kitbag changes the numbers, so each one still points to its line; ⌘Z takes that back together with your edit. If you delete the line it points to, the box shows **?**. In another editor nothing changes the numbers for you.

**The total of a sheet** is at the bottom right. It adds every line with a number, except a name's value such as `fee = 20`, a percentage, a line that is itself a total, and a line that another line uses. It is in the unit of the lines; there is no total when their units don't add up, such as grams and dollars. Select several lines to see the total of only those. Click it to show the average, the median or the count instead, or to copy it. Press ⌘T to add a line with `total` below the cursor; both shortcuts are also in the menu of a right-click on the text.

**Names for every sheet.** Under **Settings › Calculator**, write one on each line, as in `unit = 10^3`. Every sheet and the quick calculation can use them. What a currency is worth can go here too, as in `1 BTC = 60,000 USD`. A sheet can give the name another value for itself.

**Work with lines.** These are also in the menu of a right-click on the text.

| Press | To |
| --- | --- |
| ⌘\\ | Use the nearest answer above |
| ⌘T | Add a line with `total` |
| ⌘/ | Turn the selected lines into comments, or back |
| ⌃⌘↑ and ⌃⌘↓ | Move the selected lines up or down. Each `line3` keeps pointing to its line |
| ⌥⇧⌘C | Copy the selected lines, or all of them, each with its answer: `Hotel: 3 * 120 = 360` |

**How answers look.** Under **Settings › Calculator** choose the most decimals (six at first), whether thousands get commas, and how large numbers are written: all digits, short as `1.7M`, or as `1.7e21`. This only changes how answers look: later lines use every digit, and the app calculates with 38 of them. To show one answer another way, right-click it, or end its line with `to 2 dp`. The same page sets the size of the text. To give the answers more or less room, drag the edge between the text and the answers; a double click there lets it go with the window again. Copying gives at least twelve decimals, without commas. Square and cube roots are exact; logarithms, sines and other powers are exact to about 15 digits.

**Keep sheets.** The **Quick calculation** is always there and is kept in the app's settings. To keep more, choose a folder: each sheet is a `.txt` file in it. Changes are saved as you type, and if another app changes the same file meanwhile, both versions are kept. They aren't encrypted. **Save as Sheet…** turns the quick calculation into a file and starts a new one.

The list shows each sheet's name and its first line. Sheets you changed last come first in their folder; the **…** menu at the top right can sort them by name instead. Right-click a sheet and choose **Pin to Top** to keep it above the others.

**Bring your sheets from Soulver 3.** Choose **Import From Soulver 3…** in the **…** menu and pick your sheetbook. If you never moved it, it is in `~/Library/Application Support/app.soulver.mac`; Soulver's backups there work too. Kitbag copies every sheet into a new folder named **Soulver** inside your sheets folder and leaves Soulver's file as it is.

- Each sheet becomes a text file named after its first line, in the folder it had, with the dates it had.
- Line references become `line3`, pinned sheets stay pinned, and Soulver's global variables are added to the names for every sheet.
- Sheets in Soulver's trash are left out.
- At the end Kitbag tells you how many answers are the same as in Soulver. The others mostly have a date, or a currency that Soulver converted with a rate from the internet.

**Open it over any app.** Set a shortcut under **Settings › Calculator**. It opens a small window with the quick calculation, and closes it again; Escape does too, unless it can finish a name. Kitbag has to be running, so while a shortcut is set it stays in the menu bar when you close its window.

AI agents can't use this page.

## See what fills your disk

On the **Disk Usage** page (⌥⌘U), click **Scan** next to a disk or your home folder, or choose any other folder. Kitbag reads the names and sizes of files, never what is in them.

![A home folder as rings and as a list](images/disk-usage.png)

- **The rings:** the open folder is in the middle. The first ring is what it holds, the next ring is what those folders hold, and so on. Click a part to go into it, and the middle to go back up.
- **The list** has the same items, the largest first. The eight largest have a color, and the rest are gray. Files under 65 KB are counted together.
- **…** shows an item in the Finder, copies its path, opens a terminal there, or moves it to the Trash.

**Free up space.** Moving something to the Trash asks first and shows its size. The space is free once you empty the Trash in the Finder. Kitbag doesn't offer to delete folders that macOS, your apps or your account need, such as `Library` or `Documents` themselves, but you can delete things inside most of them. It doesn't judge whether your apps still need a file.

**When macOS asks for access.** The first scan may ask about your Documents, Desktop and other folders. What you don't allow is left out, and the page says how many folders couldn't be read. To see everything, turn on Kitbag in **System Settings › Privacy & Security › Full Disk Access**, then scan again. You may have to do that again after an update, because the app isn't signed with an Apple certificate.

**How it counts:**

- Sizes are the space really taken on the disk, so they can differ from the size the Finder shows.
- A file with several names (hard links) counts once. Copies that share their space on the disk (APFS clones) each count in full.
- Files that are only in iCloud take no space and aren't downloaded.
- **macOS and hidden space** is what the disk reports as used but no file explains: macOS itself, virtual memory, snapshots, and what couldn't be read.
- Other disks inside a folder are left out.

AI agents can't use this page.

## Add a Google Cloud machine

You need Google's [gcloud](https://cloud.google.com/sdk/docs/install), signed in with `gcloud auth login`.

1. Choose **File › New Host From Google Cloud…**. The app lists the machines of your current project. For another one, type its project ID and click **List Machines**.
2. Pick a machine, and change its name if you like.
3. Leave **Sign in once with gcloud now** on the first time. It runs the command shown there, which makes a key if you have none, puts its public part on Google Cloud, and remembers the machine's own key.
4. Click **Add**, then **Review and Save**.

From then on it is an ordinary host for the terminal, tests, files and agents. The app takes the user name and the way there from what `gcloud compute ssh` itself would do: straight to a public address, or through Google's tunnel (IAP) if there is none. If a public address changes later, edit the host's address or add the machine again. Machines that want a new certificate for each sign-in aren't supported.

## Add hosts from Tailscale

Choose **File › Add Hosts From Tailscale…**. Kitbag asks the Tailscale app on this Mac for your computers. Tick the ones you want, fill in the user, and click **Add**. They become ordinary hosts with their Tailscale name as the address, and nothing is saved before you review it.

- Phones and VPN exits are left out.
- **Offline** means not connected to Tailscale. A computer that is online may still not take `ssh`.
- If your network uses Tailscale SSH and asks you to sign in again in the browser, do that in the terminal. Pages that connect in the background can't.

## Move your keys into the vault

The vault keeps private keys in one encrypted file instead of loose files in `~/.ssh`.

![The vault with two keys](images/vault.png)

**Make the vault.** Open the **Vault** page and choose a master password of at least 12 characters. Several unrelated words work well.

> **Nobody can reset the master password.** If you lose it, everything in the vault is lost. Store it in a password manager.

**Move a key in:**

1. On the **Keys** page, click **Add to Vault**. If the key has a passphrase, enter it; the vault remembers it.
2. Click **Use the Vault's Copy**. The hosts that used the file now use the vault's key.
3. Review and save, then check that you can still connect.
4. Click **Move Original to Trash…**. Skip this step if another program reads that file directly.

To make a new key, click **New Key…** on the Vault page, then **Copy Public Key** and add it to your server's `~/.ssh/authorized_keys`.

**Lock and unlock.** While the vault is unlocked, any program running as you can use its keys through `ssh-agent`. By default they are taken back after 8 hours; you can choose another time, or click **Lock Now**. Quitting Kitbag doesn't lock them.

Hosts name the public key, for example `IdentityFile ~/.ssh/vault/work.pub`. This works together with `IdentitiesOnly yes`.

**Get a key back out.** **Save a Copy…** writes the private key to a normal file.

## Keep secrets in the vault

The **Secrets** page keeps passwords, tokens and other values in the same encrypted file as your keys. One unlock opens both.

A secret has a path, such as `myapp/staging/db`, and named fields, such as `user` and `password`. The part before the last slash is its folder.

**Add one.** Click **New Secret…**, enter its path, fill in the fields and click **Save**. Paths can have letters, numbers and `.` `_` `-` `@` `+`.

> **Your first secret changes the vault's file.** SSH Editor 1.1 and older can't open or sync the vault after that, so update your other Macs too. The app asks before it does this, and keeps the old file as `before-secrets.json` next to the vault until you change the master password.

**Edit one.** The panel has three tabs:

| Tab | What it shows |
| --- | --- |
| Fields | One line per field. Values stay hidden until you click the eye. |
| JSON | The whole secret as JSON, for numbers, lists and nested values |
| History | The last 10 versions. **Restore** makes an old one current again. |

A copied value is removed from the clipboard after a minute if Kitbag is still running, and isn't sent to your other devices.

**Import.** Click **Import…** and paste the text or choose a file:

- An `.env` file. `$NAME` inside a value stays as it is; it isn't replaced.
- JSON with named fields.
- What `vault kv get -format=json <path>` prints. The app doesn't connect to HashiCorp Vault itself.

If the path is already in the vault, the import becomes its new version. The file you imported from stays where it is, so delete it yourself if you no longer need it.

**Delete.** This removes the secret with all its versions. Older copies of the vault's file, such as Dropbox's version history or `previous.json` next to the vault, may still have it. If a secret leaked, change it where it is used.

The filter searches paths and field names, never values.

## Keep passwords in the vault

The **Passwords** page keeps logins for websites and apps in the same encrypted file: title, username, password, one-time codes, websites, notes and fields of your own.

**Add one.** Click **New Login…**, fill it in and click **Save**. The dice next to the password makes a random one, with 8 to 64 characters.

> **Your first login changes the vault's file.** SSH Editor 1.5 and older can't open or sync the vault after that, so update your other Macs too. The app asks first, and keeps the old file as `before-logins.json` next to the vault until you change the master password.

**One-time codes.** When a site offers an authenticator app, choose to enter the key by hand and paste it into **Key**. An `otpauth://` address works too. Kitbag then shows the current code. With the password and the code in one vault, someone who opens the vault has both. For your most important accounts, consider keeping the code somewhere else.

**Fields of your own** are for a PIN, a recovery code or anything else. The lock decides whether a field is hidden until you click the eye.

**Import.** Export a CSV file from 1Password, LastPass or Chrome and choose it with **Import…**. Logins that are already here are skipped. Columns the app doesn't know become fields. Delete the CSV file afterwards, because anyone can read it.

The last 10 versions of each login are under **History**. The filter searches titles, usernames and websites.

## Fill logins in Chrome

1. On the **Passwords** page, click **Fill in Chrome…** and turn on the switch.
2. In Chrome, open `chrome://extensions` and turn on **Developer mode**.
3. Click **Show Folder in Finder** and drag the folder **Chrome Extension** onto that page. Pin Kitbag in Chrome's toolbar.

On a login page, click the extension or press ⇧⌘U, then click a login. It fills the username, the password or the one-time code, whichever the page asks for. You send the form yourself. **New login** saves one for the page you are on; leave the password empty to get a random one. If another extension already uses ⇧⌘U, set a shortcut at `chrome://extensions/shortcuts`.

After an update of Kitbag, click the reload arrow of the extension at `chrome://extensions`.

**Next to 1Password or LastPass.** The extension runs only after your click. It adds no icons to web pages, never offers to save, and changes nothing in other password managers.

**Which pages get a login.** A login for `github.com` is offered on `github.com` and pages below it such as `gist.github.com`, never on another site. It isn't offered on pages without `https`, unless you saved the website with `http://`. Parts of a page that come from another site aren't filled.

**What reaches Chrome.** The extension sees titles and usernames for the page you opened it on, and a password only when you click its login. **Copy** goes through Kitbag, which clears the clipboard after a minute. Kitbag answers only its own helper, started by the real Google Chrome; other browsers don't work. While Chrome has an update waiting, it may be refused too, until you relaunch Chrome. Chrome itself, and other extensions you allowed on a site, can read what is typed into its pages.

## Let AI agents use secrets and servers

**This is experimental, and off until you turn it on.** Agents such as Claude Code and Codex can then run a command with your secrets without being given the values. Kitbag runs the command, puts the secrets in its environment variables, hides them in the output, and asks you first. Agents can also run commands on your servers, without getting a key.

### Set it up

1. Move Kitbag to your Applications folder.
2. On the **Agents** page, turn on **Let agents ask**. From now on the app stays in the menu bar when you close its window. The icon shows whether the vault is locked.
3. Next to your agent, click **Copy Setup Command**. Run it once in a terminal, and start the agent again. Other agents that support MCP need this program as a stdio server: `Kitbag.app/Contents/MacOS/kitbag-mcp`.
4. Click **Share a Folder**, **Share a Login** or **Share a Server** and choose one. Agents see nothing until you do.

Codex gives up on a tool after 5 minutes. For longer commands, add `tool_timeout_sec = 900` under `[mcp_servers.kitbag]` in `~/.codex/config.toml`.

### What agents can do

| Tool | What it does | Do you have to approve? |
|---|---|---|
| `list_secrets` | Shows the names of secrets and fields in shared folders, and of shared logins, never values | No |
| `run_command` | Runs a command with secrets such as `DB_PASSWORD` from `myapp/staging/db#password` | Yes. You can remember the exact same request for 1 hour |
| `read_secret` | Gives the agent a value | Yes, every time, and only for secrets you allowed it for |
| `add_secret` | Adds a new secret to a shared folder, also with random passwords the agent doesn't see | Yes |
| `list_hosts` | Shows the names of shared servers | No |
| `run_on_host` | Runs one command on a shared server | Yes. You can remember the exact same request for 1 hour |

Agents can't change or delete a secret. To let them read one, open it on the **Secrets** page and choose **Let Agents Read Its Values** from its menu. A value that was read becomes part of the conversation, which goes to the company that runs the agent.

You approve with Touch ID or your Mac's password. A question that isn't answered within 2 minutes counts as no. While the vault is locked, agents get nothing, and a notification tells you that one asked.

A shared login has a name such as `login:github-3f2a`, and the fields `username`, `password` and `code`, plus your own. `code` is the one-time code of the moment the command starts. Agents can't add or change logins.

A command runs in `zsh` with no input, and is stopped after 10 minutes. When it ends, everything it started is stopped too.

### Servers

The question shows the command, the address, the hosts on the way, and any program ssh starts on your Mac to get there. If one of these changes, for example because the SSH config was edited, you are asked again. The vault has to be unlocked, because the list of shared servers is kept in it.

An agent's command can't answer questions, accept a new host key or open tunnels. Connect once yourself before you share a new server. After 10 minutes the connection is closed, but the server may let the command go on.

A key in the vault normally goes to macOS's `ssh-agent`, where every program of yours can use it, agents included. To prevent that, turn on **Ask before each use** for the key on the **Vault** page. Kitbag then uses it only for a command, connection test or [built-in terminal](#use-the-built-in-terminal) connection you approved. Other terminals, git and other programs can't use it any more.

The log on the **Agents** page shows what was asked for and what you decided. It is kept for 90 days on this Mac, without values or output.

### What this doesn't protect against

It keeps values out of conversations and stops accidents. It doesn't stop a program that is out to get them:

- **Read the command before you allow it.** It runs outside the agent's own sandbox, and with the secret it can do whatever you could.
- **Hiding is not perfect.** Kitbag hides values as they are and in common forms, such as base64. A command can disguise a value in other ways, write it to a file, or send it somewhere. Values shorter than 4 characters aren't hidden.
- **What a server prints isn't filtered.** Values are hidden only in commands that run on your Mac with secrets.
- **Scripts can change.** You approve `./deploy.sh`, not what is in it. Your shell's startup files, such as `~/.zshenv`, also run and also see the secrets.
- **Programs running as you can look.** While a command runs, other programs of your user can read its environment variables, and could use the key it signs in with.
- **The agent's name isn't checked.** Any program of your user can ask, and call itself what it wants.

## Sync the vault

Only the encrypted vault file is synced. Your SSH config isn't.

On the Vault page, click **Set Up…** and choose one:

- **Dropbox or Folder:** any folder that syncs by itself, such as Dropbox or iCloud Drive.
- **S3 Bucket:** needs the `aws` command (`brew install awscli`) and a profile that works, which you set up with `aws configure`. Kitbag never sees the credentials. The profile needs `s3:GetObject` and `s3:PutObject` for the file, and `s3:ListBucket` for the bucket. For another service that works like S3, enter its address too. It has to support conditional writes (`If-Match` and `If-None-Match`).

**On your other Mac,** open the Vault page and click **Open a Vault From Dropbox or S3…**. Choose the same place and enter the master password.

The vault syncs when you unlock it, when you change it, and when you return to the app. If both Macs made changes, they are combined. If both changed the same key, the later change wins. If both changed the same secret or login, the later change becomes current and the other stays in its history.

**Changing the master password** makes the other Macs ask for the new one at their next sync. Older copies of the file, such as Dropbox's version history, still open with the old password. If the old password leaked, replace the keys on your servers too.

## How the vault is encrypted

- The file is `~/Library/Application Support/Kitbag/Vault/vault.json`.
- The master password goes through PBKDF2-HMAC-SHA256 with 1,000,000 rounds and a random salt.
- The result unlocks a random 256-bit key, which encrypts everything else with AES-256-GCM: key names, private keys, passphrases, public keys, the paths, fields and old versions of secrets, and everything in logins. A file that was changed or damaged is refused.
- Readable to anyone who has the file: a random vault ID, the file format, the salt, the number of rounds, and when the password was last changed.
- Private keys go to `ssh-agent` through a pipe and aren't written to disk unencrypted. Public keys are plain files in `~/.ssh/vault`.

This protects the file if someone copies it or gets into your Dropbox or bucket. It doesn't protect against malware running on your Mac while the vault is unlocked. The code hasn't had an independent security review.

## Other pages

- **Known Hosts** lists saved server keys, including hidden (hashed) names of hosts in your config. **Forget…** removes one after making a copy of the file.
- **Keys** lists private key files, which hosts use them, and problems such as wrong permissions.
- **Tunnels › Cloudflare** shows the `cloudflared` tunnels that run on this Mac. It only shows them. For the other tabs, see [Open a server's ports on this Mac](#open-a-servers-ports-on-this-mac).
- **Doctor** finds mistakes in your config: missing keys, undefined jump hosts, files that ssh never reads, host-key checking turned off, and more.

## Settings

Press ⌘, to open them.

- **Read-only folders** (General): for config files that a script or another tool writes. Their hosts are shown but locked until you unlock them.
- **Terminal:** where **Connect** opens, the shortcut for the terminal window over any app, and the font, Option key and clipboard of the built-in terminal, and whether a connection ends when the server stops answering.
- **Calculator:** the shortcut that opens the calculator window over any app.
- **Commands:** the `Match exec` commands you have allowed.
- **Appearance:** light or dark, accent color, and window style.

## Keyboard shortcuts

| Keys | Action |
| --- | --- |
| ⌘K | Search |
| ⌘N, ⇧⌘N | New host, new group |
| ⌘S | Review and save |
| ⌘Z, ⇧⌘Z | Undo, redo |
| ⌘O, ⇧⌘O | Connect, open in Kitbag |
| ⇧⌘C | Copy the ssh command. In the calculator: copy the answer |
| ⌘D | Duplicate the host. In the terminal: split to the right |
| ⇧⌘D | In the terminal: split downward |
| ⌘1 to ⌘9 | Hosts, Known Hosts, Keys, Vault, Secrets, Agents, Tunnels, Doctor, Terminal |
| ⌘0 | Passwords |
| ⌥⌘F | Files |
| ⌥⌘K | Connections |
| ⌥⌘S | Snippets |
| ⌥⌘C | Calculator |
| ⌥⌘U | Disk Usage |
| ⇧⌘B | Browse the files of the selected host |
| ⌥⌘T | New terminal tab on this Mac |
| ⌘T | New tab like the open one, or on this Mac if none is open |
| ⌘W | In the terminal: close the pane, or the tab if it has only one |
| ⇧⌘K | In the terminal: insert a snippet |
| ⌃⌘. | In the terminal: disconnect, or stop the program in a tab on this Mac |
| ⇧⌘[, ⇧⌘] | In the terminal: previous or next tab |
| ⌘[, ⌘] | In the terminal: previous or next pane. In Files: back or forward |
| ⌃⌘←, ⌃⌘→, ⌃⌘↑, ⌃⌘↓ | In the terminal: go to the pane on that side |
| ⌘↑ | In Files: enclosing folder |
| ⌘F, ⌘+, ⌘- | In the terminal: find, bigger or smaller text |
| ⌥⌘1, ⌥⌘2, … | Go to a group |
| ⌥⌘←, ⌥⌘→ | Previous or next group |
| ⌃⌘S | Show or hide the sidebar |

## If something goes wrong

- **macOS won't open the app.** Go to **System Settings › Privacy & Security** and click **Open Anyway**.
- **Connect does nothing.** Allow Kitbag to control your terminal in **System Settings › Privacy & Security › Automation**.
- **"Permission denied" for a host with a vault key.** Unlock the vault. If the panel says its key is in the vault, click **Open Vault**.
- **The Chrome extension can't reach Kitbag.** Turn on the switch under **Passwords › Fill in Chrome…**. If you moved the app, open it once from its new place.
- **"Google refuses requests for now."** Wait a few minutes. To prevent it, give the drive [your own client ID](#open-google-drive-or-dropbox).
- **"Not synced."** The Vault page shows the reason under the sync location. For a folder, check that Dropbox is running.
- **A save went wrong.** Choose **File › Restore a Backup…**.

To report a problem, [open an issue](https://github.com/ace3/kitbag/issues). Remove real host names, addresses and user names first. Never include private keys.
