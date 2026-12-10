# What’s New in Nido

Every Nido release, newest first. The first time Nido opens after an update, it shows the notes for the installed version (choose Help › What’s New in Nido to read them again).

## [0.12.0] – 2026-12-10

### Linux VMs
- **Private network.** A Linux VM can join Nido’s private network: a second network card that reaches only the other member VMs, on 10.97.0.0/24, with no internet and no address on your Mac. It’s off by default: use `nido create --private-network`, `nido net private on|off` or Settings › Network, with the VM stopped. Clones don’t join it.
- **USB devices (macOS 27).** Give a USB device of your Mac to a Linux VM running in the app. Turn on **USB devices** in the VM’s Settings › Sharing (or `nido usb on <vm>`) with the VM stopped, choose **Use with Nido** for the device in Virtual Machine Accessories in the menu bar, then attach it from the USB button of the VM’s window or with `nido usb attach`. The VM can do anything the device allows, and your Mac can’t use it meanwhile. A Debian VM needs `linux-image-arm64`: its cloud kernel has no USB.
- **Port forwards in Settings.** Settings › Network lists a VM’s port forwards and adds or removes them, with the same rules as `nido net forward`.
- **Installer ISOs, all the way.** A VM made with `nido create --iso` now has a screen, a keyboard and a pointer, so you can use the installer from its window. Once the system is installed, `nido iso detach <vm>` or **Detach** in Settings › General removes the ISO; the file itself is never touched.

### macOS VMs
- **Nido’s key without agent access.** A macOS VM made with its account but without agent access now gets Nido’s key authorized after its first start on the controlled network, so `nido ssh` works. On Apple’s network, the Terminal Access panel says how to do it.

### Fixes
- `nido ssh` shows the FileVault hint only when the macOS VM refused the key.
- Two `nido mcp --fresh` sessions from the same base no longer fail when they start together.
- Blocked-connection notices no longer show old entries again after the log rotates.

## [0.11.0] – 2026-12-10

### Linux VMs
- **Port forwards.** On the controlled network a VM can offer TCP ports to your Mac, on 127.0.0.1 only: `nido net forward add <vm> 8080:80`, `list` and `remove`, with the VM stopped. There are none by default, and any program on your Mac can connect to a forwarded port. Clones don’t inherit forwards.
- **Fedora 45.** `nido create --image fedora-45` makes a Fedora Cloud 45 VM (Apple silicon), its image verified with Fedora’s signed CHECKSUM. Packages come from mirrors.kernel.org, the only site on its base list, and SELinux stays enforcing.
- **From an installer ISO.** `nido create <name> --iso <file>` makes a Linux VM that starts the installer of any distribution: an empty disk, the ISO attached read-only, the controlled network with nothing allowed. Nido doesn’t set it up: no key and no Guest Tools.

### macOS VMs
- **Clipboard when you ask.** Turn on **Share clipboard** in the VM’s Settings › Agent, then choose **Edit › Send Mac Clipboard to VM** or **Edit › Copy VM Clipboard to Mac**. Plain text only, up to 1 MiB, and only when you choose the command: nothing is ever copied automatically. It needs Nido Agent 1.0.8.
- **Disks that stay small when copied.** New macOS VMs get an ASIF disk (Apple Sparse Image Format), which keeps its small size on an external drive or in an archive. Existing VMs keep their disk.

### Guest Tools 1.6.1
- Ollama runs on Fedora with SELinux enforcing.

## [0.10.1] – 2026-11-24

### A Mac for Agents
- **The agent sees the menu bar and the Dock.** After the app’s controls, `ui_tree` now lists the menus of the app that owns the menu bar, the status items on the right and the Dock, each under its own header. It needs Nido Agent 1.0.7.
- **The agent reads text that has no controls.** The new `read_text` action (the MCP tool `read_text`, or `nido act <vm> ocr`) reads the text on the VM’s screen (images, canvases, some web pages) with the position of each line, so the agent can click it. The text is recognized on your Mac from a sharp capture of the VM’s display: nothing is installed in the VM and nothing leaves your Mac.
- **Clipboard.** `set_clipboard` puts text on the VM’s clipboard (up to 1 MiB), so the agent pastes long text with ⌘V instead of typing it; `get_clipboard` reads what an app in the VM copied (`nido act <vm> clipboard-set` and `clipboard`). An item marked concealed, such as Nido’s own password copy or a password manager’s, is never shown. Your Mac’s clipboard is never touched, and the activity log keeps only the number of characters.

### Fixes
- **Allowing a domain on a base skips fresh copies that ended in the meantime**; if a copy’s list is damaged, Nido tells you to run `nido net reset`.

### Nido Agent 1.0.8
- Adds the menu bar and the Dock to `ui_tree` (1.0.7) and the clipboard (1.0.8). Update it from the VM’s **Settings › Agent** or with `nido agent setup <vm>`.

## [0.10.0] – 2026-11-22

### Intel Macs (experimental)
- **Nido now runs on Intel Macs with macOS 26, for Linux VMs.** Debian 13 and Ubuntu Server 26.04 and 24.04 use their amd64 cloud images, verified as on Apple silicon. Nido is now one universal app with one universal `nido` command.
- **What Intel Macs don’t get:** macOS VMs and the agent Mac, Rosetta, suspend, and snapshots of a running VM (snapshots of a stopped VM work). Ollama runs on the VM’s CPU: choose a small model.
- **A VM made on one kind of Mac doesn’t start on the other.** Nido says so before touching it; you can still show it in the Finder or delete it.
- **Experimental:** this version hasn’t started a VM on an Intel Mac yet. If you have one, please try it and report what happens in an issue on Nido’s GitHub page.

### Apple silicon
- Nothing changes for your VMs. New Linux VMs get Guest Tools 1.6.0.

### Guest Tools 1.6.0
- Installs Ollama on amd64 VMs too.

## [0.9.4] – 2026-11-22

### A Mac for Agents
- **An agent can read the controls of the app on screen.** The new `ui_tree` action (the MCP tool `ui_tree`, or `nido act <vm> ui-tree`) lists the frontmost app’s buttons, fields and texts with their names and frames. The value of a password field never leaves the VM.
- **See what an agent did.** **Agent Activity** (the list icon in the VM’s toolbar, or **Activity…** in Settings › Agent) and `nido agent log <vm>` show each session’s actions: what the agent looked at, where it clicked, which keys it pressed. Typed text is never recorded, only its length.
- **Checkpoints.** Before a risky step an agent can save the VM with its memory (`checkpoint`) and go back to that moment if the step goes wrong (`rollback`). It keeps at most 3, sees only its own and never touches your snapshots; they show an **Agent** label in the snapshot list.
- **Files in and out.** `put_file` and `get_file` copy files into and out of `~/NidoTransfer` in the VM (up to 1 MiB for an agent; `nido act <vm> put-file` and `get-file` up to 16 MiB). There is no shared folder.
- **A fresh Mac for each session.** `nido mcp --fresh <base>` gives each agent session its own copy of a stopped macOS VM, started without a window and deleted with its files when the session ends. `--keep` keeps the copy as an ordinary VM.
- **The agent learns what the network blocked.** On the controlled network an agent is told which domains Nido blocked, so it stops and asks you to run `nido net allow` instead of thinking the site is down. A domain allowed on a base reaches its fresh copies at once.

### Fixes
- **When the VM’s screen is locked, the agent is told so**, instead of getting a capture error.
- **Starting a third macOS VM explains Apple’s limit**: at most two macOS VMs can run at once.

### Nido Agent 1.0.6
- Adds `ui_tree` (1.0.5) and the file transfer (1.0.6). Update it from the VM’s **Settings › Agent** or with `nido agent setup <vm>`.

## [0.9.3] – 2026-11-17

### A Mac for Agents
- **An agent can zoom in to read small text.** The new `zoom` action (the MCP tool `zoom`, or `nido act <vm> zoom X Y W H`) shows a part of the latest screenshot at the full resolution of the VM’s display. Clicks still use the coordinates of the latest screenshot. It needs Nido Agent 1.0.4.

### Fixes
- **`nido ssh` tells you what to do when a macOS VM is waiting at its login window** (FileVault), instead of showing only ssh’s “Permission denied”.
- **Settings › Agent no longer asks the Keychain again and again** while a stored password can’t be used, and the warning goes away when you fix the password from Terminal.
- **What an interrupted clone leaves behind is removed together with its Keychain item**, and the cleanup never touches an installation that is still running.

### Nido Agent 1.0.4
- Adds zoom. Update it from the VM’s **Settings › Agent** or with `nido agent setup <vm>`.

## [0.9.2] – 2026-11-16

### Fixes
- **In full screen, the VM’s toolbar comes down below the menu bar.** When you move the pointer to the top of the screen, macOS shows the menu bar and the window’s title bar, and Nido’s toolbar now appears under them, as in the system’s apps. Before, on a screen without a notch (an external display, for example), the menu bar covered it and its buttons, Exit Full Screen included, couldn’t be clicked.
- **The 0.9.1 notes show every character correctly** in English and German.

## [0.9.1] – 2026-11-16

### Fixes
- **A VM password that can’t be read is no longer taken for a missing one.** **Settings › Agent** shows the field to enter it again, and `nido agent setup` asks for it; cloning or starting such a VM points you there.
- **When the first start can’t authorize Nido’s key**, the password field appears in **Settings › Agent** right away, and the note in the VM’s window goes away after 30 seconds.
- **If the key is authorized but the Keychain refuses the password**, the setup goes on and tells you, instead of failing.
- **The password goes only to the `ssh` that Nido itself started**, and an install that stopped halfway no longer leaves its password in the Keychain.
- **Copy to the VM’s clipboard is turned off when it can’t work**, and says why, for example when the VM isn’t running in Nido.
- **Terminal Access** has the right steps for a VM created with an account; the New VM wizard checks the account once you stop typing; `nido start` prints nothing more after the VM stops.

## [0.9.0] – 2026-11-15

### A Mac for Agents
- **An AI agent can use a separate macOS VM while you keep using your Mac.** Claude Code first, any MCP client after: `nido mcp <vm>` starts an MCP server (status, screenshot, click, drag, scroll, type, key, wait), `nido act <vm> …` does the same actions from the shell with JSON output, and `nido skill install` installs the skill that teaches the agent to look, act and check.
- **Your Mac stays yours.** Nido Agent, a small signed app inside the VM, captures the screen and posts input there over a private channel: your Mac’s pointer, keyboard and clipboard are never touched. Only your user on your Mac can reach the channel, and only for the VM you named.
- **Off by default, per VM**: turn it on in **Settings › Agent** or with `nido agent enable <vm>`, then install Nido Agent with **Install Nido Agent** or `nido agent setup <vm>` and allow Screen Recording and Accessibility in the VM. While an agent works, a banner shows in the VM’s window and a mark in the library; the VM’s screen size stays fixed while agent access is on.
- **With FileVault in the VM**, an agent can work only after you log in at each start. Nido explains it and never changes FileVault.

### macOS 27: A VM Ready Without Setup Assistant
- **On a Mac with macOS 27, with a macOS 27 image, the New VM wizard creates the account for you** (so does `nido create --ipsw … --account "Full Name"`, with `--agent` for agent access). The first start skips Setup Assistant, logs in by itself and turns on Remote Login. With agent access on, Nido also installs Nido Agent: the only step left is the two permissions.
- **The account password is generated by default (or you choose it) and stays in your Mac’s Keychain**, one item per VM, deleted with the VM. See it in **Settings › Agent** after Touch ID, or with `nido agent password <vm>`; **Copy to the VM’s clipboard** keeps it there for 60 seconds so you can paste it in the VM. Nido uses it once to authorize its key. On older Macs or images, it asks for the password once, when needed.

### Download macOS from Apple
- **`nido image macos` shows the macOS version Apple offers for this Mac and its size**; with `--download` it downloads it. The download resumes if interrupted, is checked before use and comes only from Apple’s servers. The New VM wizard has **Download from Apple**, with a confirmation first. Nido never goes online on its own.

### Terminal Access
- **Type in VM follows the VM’s keyboard layout**: choose the **Guest keyboard** for each VM, and commands arrive intact even when your Mac and the VM use different layouts.

### Nido Agent 1.0.3
- The version shipped in the app. Update it from the VM’s **Settings › Agent**.

### Fixes
- **The progress lines of `nido agent setup` appear as they happen**, also in a pipe or a file.

## [0.8.1] – 2026-11-14

### Languages
- **Choose Nido’s language in Settings › General › Language**: English, Italian, German, Spanish, French or the same as the system. Nido closes and opens again in the new language; with a VM running, it first asks what to do with it, as when you quit. It’s the same setting as System Settings › General › Language & Region › Applications.

### Library
- **Each VM has its own color**: its mark in the library shows the system’s logo (Debian’s swirl, Apple’s logo for macOS; Ubuntu keeps its letter) on one of eight quiet tints. The New VM wizard proposes a color no other VM has; change it any time in **Settings › General › Color**.

### Fixes
- **The system tiles of the New VM wizard line up**: a name or a detail on two lines (“Ubuntu Server”, longer translations) no longer makes its tile taller than the others or shifts them.

## [0.8.0] – 2026-11-13

### Languages
- **Nido now speaks English, Italian, German, Spanish and French**: the app, the `nido` command, the release notes and the README. English is the base language. The app follows the language you use in macOS and falls back to English for any other language.
- The `nido` command follows the system language. Set `NIDO_LANGUAGE` (`en`, `it`, `de`, `es` or `fr`) to choose another one, for example in scripts that read its output.

### Nido Guest Tools 1.5.0
- **Messages about Ollama and models now appear in your language**: the Guest Tools send a stable code with each error and warning, and the app shows its own text for it. Earlier Guest Tools still send their messages in Italian, and Nido shows them as they arrive: reinstall the Guest Tools from the VM’s settings to get the new version in existing VMs.

### The nido Command in the Menu
- **Nido › Install the nido Command…** creates `~/.local/bin/nido`, a link to the command, which now lives inside the app (along with `gvproxy`): the command updates with the app. If `~/.local/bin` isn’t in your `PATH`, Nido tells you. A copy installed earlier by `scripts/install.sh` is replaced only after you confirm.
- **Nido › Remove the nido Command** removes the link only if it points to Nido.
- When you open Nido straight from the DMG, it doesn’t install the command and asks you to move it to Applications first.

### Updates
- **Nido › Check for Updates…** looks for a new version. Nido never goes online on its own: automatic checks run only if you turn them on (when Nido asks at its second launch, or in **Settings › General › Check for updates automatically**, off by default).
- **Never with a VM running**: while a VM is running, in the app or with `nido start`, a downloaded update waits. It installs when you quit Nido with no VM running, and a notice tells you which VMs are holding it back.
- Every update is signed (EdDSA) and downloaded over HTTPS; Nido rejects an update or a list of versions without a valid signature.

### Developer ID Signing
- **Nido is signed with a Developer ID certificate and notarized by Apple**: it opens without working around Gatekeeper. The app, the `nido` command, `gvproxy` and Sparkle all carry the same signature, with the Hardened Runtime.
- The SHA-256 checksums and the list of components (SBOM, SPDX) are published next to the DMG.

### Keychain
- **After the signing change, macOS may ask once more for access to the Hugging Face token** stored in the Keychain. Allow it once; if the token can no longer be read, enter it again in **Settings › Hugging Face**.

### Security
- **A VM can no longer make Nido quit**: out-of-range values sent by the guest (the monitor’s percentages, the sizes and progress of Ollama models) used to crash the app, and every running VM with it. They’re now capped before they’re shown.
- **Chat and console no longer freeze the app**: a local chat reply or console output crafted to slow Nido down is read in chunks and in linear time, without holding up the other VMs. Chat replies also have a size limit.
- **The update address is always Nido’s own**: a value left in the app’s preferences can no longer replace it. Updates were signed either way.

## [0.7.6] – 2026-11-10

### Images
- **`nido image check` shows the Debian build** it checked, for example `debian-13: up to date (build 20261103-2651)`; `nido image update` tells you which build it downloaded.
- **`nido image reset <id>`** forgets the build and signature already accepted for an image, after you confirm. You only need it if Nido keeps rejecting a list as “older than the one already accepted”; the rejection message now points to it instead of a file to delete by hand. The image in the cache stays.

### Controlled Network
- The Network tab’s **Turn Off** suggestion and the count of hidden local noise lines are now covered by a UI test.

## [0.7.5] – 2026-11-10

### Controlled Network
- **The Network tab offers to turn off background requests** in Linux VMs created before Nido 0.7.4: **Turn Off** stops them right away (with the VM running), and **Not Now** stops asking for that VM. The option is still in Settings › Guest Tools.
- **The Network tab says how many lines of local noise it hides** (IPv6 multicast and link-local, broadcast) and how to see them with `nido net log --all`.

### Images
- **Debian: checked builds.** Nido also reads the build manifest Debian publishes next to the image, and rejects inconsistent files or a build older than the one already accepted, before downloading. Debian doesn’t sign its cloud images: this isn’t a signature, but it stops an old copy from being served again.
- **Ubuntu: ready for a key change.** Nido can accept both the current signing key and the one announced as its successor, so a key change doesn’t block downloads.

### VM Window
- The compact toolbar (the **More** menu) is now covered by a UI test: in a narrow window, Pause and Stop stay visible and the items in More work.

## [0.7.4] – 2026-11-10

### A Cleaner Controlled Network
- **Debian no longer looks for changelogs online**: every hour, `apt-listchanges` tried to download them from `metadata.ftp-master.debian.org` (the cloud image doesn’t include them), and the log filled up with blocks. New Linux VMs have it turned off; for VMs created earlier, use **Settings › Guest Tools › Background requests · Turn Off**.
- **Local noise no longer shows up in the log**: IPv6 multicast and link-local announcements (`ff02::…`) and broadcasts from the VM’s network interface, which never leave the VM, are no longer printed by `nido start` or shown in the Network tab. `nido net log` says how many lines it hid; `nido net log --all` shows them.

### Ubuntu Images
- **A checksum list signed before the last one already accepted is rejected**: anyone serving an old (but signed) list to hold the cache on an earlier build is stopped before the download.
- **If Ubuntu changes its signing key**, Nido says so (“signed with a key Nido doesn’t know”, with the key ID) instead of a generic “invalid signature”.

### VM Window
- **In a narrow window**, the buttons that don’t fit (Suspend, Snapshots, Settings, Terminal Access, Enter Full Screen) move to the **More** menu; Pause, Resume, Start and Stop always stay visible.

## [0.7.3] – 2026-11-10

### Settings While the VM Is Running
- **The Settings button is there even while the VM is running**, in the VM window and on its card in the library. CPU and memory stay locked until the VM is stopped; the actions inside the VM (Guest Tools, **Background requests · Turn Off**) are meant to be used while it runs.

## [0.7.2] – 2026-11-09

### Ubuntu Images: Signature Verified
- **Nido verifies Ubuntu’s signature on the checksum list** (`SHA256SUMS.gpg`) before using it, both when downloading and with `nido image check`. Ubuntu’s key is built into Nido; you don’t need `gpg`. If the signature is missing or doesn’t match, Nido doesn’t download the image. The Download step says so: “SHA-256 checksum · Ubuntu signature”.
- Debian doesn’t publish a signature for its cloud images: for Debian, Nido still verifies the checksum over HTTPS.

### A Cleaner Controlled Network
- **apt’s SRV queries are turned off in every new Linux VM**, Debian included (they used to show up in the log as blocks on every `apt update`).
- **VMs created earlier**: VM Settings › Guest Tools › **Background requests · Turn Off** applies the same settings over SSH while the VM is running. On Ubuntu, it also turns off snap, news, Ubuntu Pro and the new-release check.
- Also tested live on Ubuntu 24.04.

### Fixes
- Image cache: if the new image can’t be saved, its new checksum no longer stays next to the old image, and a cache check that overlaps a download of the same image no longer downloads it a second time.

## [0.7.1] – 2026-11-09

### A Quieter Ubuntu on the Controlled Network
- New Ubuntu VMs no longer try to reach snap (`api.snapcraft.io`), the news in the login message (`motd.ubuntu.com`), Ubuntu Pro (`contracts.canonical.com`), the new-release check (`changelogs.ubuntu.com`) or `entropy.ubuntu.com`, and apt no longer asks for SRV records: the network log no longer fills up with blocks. Packages, security updates and the clock work as before.
- To turn them back on in the VM: `sudo systemctl unmask snapd.service snapd.socket snapd.seeded.service` (and the same for the other units), then allow the domain from the Network tab.
- Ubuntu VMs created earlier don’t change.

### Fixes
- **Safer qcow2 images**: a qcow2 that uses the same cluster twice, or that describes far more data than the file contains, is rejected before anything is written to the disk. This only affects `--image-file` with specially crafted files; Ubuntu’s images work as before.

## [0.7.0] – 2026-11-09

### Images: New Builds
- **Nido tells you when Debian or Ubuntu publishes a new build** of an image already in the cache (usually with security fixes). Until now, the downloaded copy stayed the same forever, with no notice.
- In the New VM wizard, Download step: when the image is already in the cache, there’s **Check for a New Build**. If there is one, the Download button fetches it, verifies it and replaces the old one.
- From Terminal: `nido image list` (catalog and cache, no network), `nido image check [id]` and `nido image update <id>`.
- The check downloads only the checksum list, never the image, and runs only when you ask. Existing VMs don’t change.

### Fixes
- **`nido ssh` uses the key the VM was created with.** For a VM created with a key other than the default ones in `~/.ssh`, it answered “Permission denied (publickey)”. It also works when the private key lives only in an agent (a password manager, for example). A `-i` after `--` is still tried.

## [0.6.0] – 2026-11-03

### Controlled Network: Back by Default
- **New VMs start on the controlled network again** (Linux and macOS), and it now also works with IP forwarding turned off on the Mac, which is the macOS default. The 0.5.1 warning about IP forwarding is gone: Nido no longer reads or changes `net.inet.ip.forwarding`.
- Behind the scenes, each controlled VM has its own `gvproxy`, a small third-party program that does the NAT instead of vmnet. Nido’s filter still decides first, for every packet. If `gvproxy` doesn’t start or stops, the VM is left without a network and Nido tells you: never Apple’s NAT in its place.
- `gvproxy` (gvisor-tap-vsock 0.9.0, Apache-2.0) is the only third-party program inside Nido: its version and checksum are pinned, it’s never downloaded while the app is running, and it carries Nido’s signature. Licenses and notices are in the app. To a firewall on the Mac, allowed traffic goes out as `gvproxy`.
- **SSH on `127.0.0.1`**: `nido ssh`, `nido ip` and the app’s SSH commands reach a controlled VM through a local port (it changes at every start; the host key is still recognized). The VM always has the address `192.168.127.2`. VMs on Apple’s NAT don’t change.
- **Removing a domain really closes the VM’s open connections**: the relay used to cut them without the VM knowing, and a download in progress would hang; now the VM gets a reset and the program fails right away.
- **Base list for macOS**: new macOS VMs start with Apple’s servers for activation, update checks and the clock (`albert`, `gdmf`, `mesu`, `swscan`, `swdist`, `time` on `apple.com`) instead of an empty list: Setup Assistant gets to the desktop and `softwareupdate --list` works. To download an update, you also need `updates.cdn-apple.com` and `updates-http.cdn-apple.com`; Apple ID, iCloud and the App Store still have to be allowed by hand.
- **“Type in VM” now types Shift characters correctly** (such as `$` and `"` on a German keyboard): before, they reached the macOS VM without Shift.
- If a controlled VM from 0.5.x was suspended, it starts from scratch (the saved state isn’t compatible).
- **Debian VMs from 0.5.0 without the first-boot packages**: Nido doesn’t install them afterwards (cloud-init installs them only at first boot). With the VM running and online (`deb.debian.org` is on the base list), install them over SSH: `nido ssh <vm> -- sudo apt-get update`, then `nido ssh <vm> -- sudo apt-get install -y ca-certificates curl wget git python3 python3-venv python3-pip openssh-server iproute2 procps util-linux jq tar zstd`. Or create the VM again.

## [0.5.1] – 2026-11-02

### Ubuntu Server
- **Ubuntu Server 26.04 LTS and 24.04 LTS** as systems for Linux VMs, alongside Debian 13: in the New VM wizard (the Ubuntu Server tile, where you choose the version) or with `nido create --image ubuntu-26.04` / `ubuntu-24.04`.
- The images come from `cloud-images.ubuntu.com` and are verified with SHA-256 before use.
- Ubuntu publishes arm64 images only in qcow2 format: Nido converts them to a sparse disk by itself, with no external tools. This also applies to a local image with `--image-file`.
- The library and `nido list` show each VM’s distribution.
- Guest Tools can be installed on Ubuntu too.
- Controlled network base list for Ubuntu: `archive.ubuntu.com`, `security.ubuntu.com`, `ports.ubuntu.com`, plus Ollama and `time.cloudflare.com`. The clock of new Ubuntu VMs syncs with `time.cloudflare.com`.

### Controlled Network: Now a Choice
- **New VMs start on Apple’s NAT.** With 0.5.0, a new VM on the controlled network couldn’t reach any site, not even the allowed ones, on a Mac with default settings: the controlled network only works with the Mac’s IP forwarding turned on (`net.inet.ip.forwarding`), and it’s usually off. `docs/SECURITY.md` explains why.
- Turn on the controlled network in the VM’s settings, Network section. New Linux VMs already have the base list ready; macOS VMs have an empty list.
- If IP forwarding is off, the confirmation for turning on the controlled network says so, and every start of a controlled VM shows a warning (`nido start` too). Nido reads the setting but doesn’t change it.
- VMs created with 0.5.0 stay on the controlled network: if they can’t reach the internet, turn it off in the VM’s settings. A Debian VM created without a network didn’t install the first-boot packages.

## [0.5.0] – 2026-10-29

### Controlled Network for VMs
- **New VMs reach the internet only for allowed domains.** Nido sits on the VM’s “network cable”: it answers the VM’s DNS queries and lets through only connections to the addresses it resolved for a domain on the list. Everything else is blocked: addresses never looked up by name, DNS to other servers, IPv6, ICMP, the Mac’s services (SSH from the Mac to the VM still works).
- Base list for Linux VMs: `deb.debian.org`, `registry.ollama.ai` and Ollama’s model storage, `time.cloudflare.com`. Existing VMs stay on Apple’s NAT until you turn on the controlled network in the VM’s settings, Network section.
- If the controlled network doesn’t start, the VM is left without a network and Nido tells you: never the NAT in its place.
- **Notices**: every block arrives as a Nido notification, with the VM, the destination and the port; repeated blocks are combined into one notice with a count. With the app closed, `nido start` writes a line in Terminal and the app shows the notices at its next launch. Network noise at startup (local IPv6, broadcast) stays in the log only.
- **Allow** in the notice adds the domain to the list, with Touch ID or the Mac password, and takes effect right away, without restarting the VM. Removing a domain asks for nothing and cuts its open connections right away; turning off the controlled network also asks for Touch ID.
- Network log in the VM window (Network tab) and with `nido net log`: time, domain, address, port, bytes, outcome. Never the content of the traffic.
- `nido net list|allow|deny|reset` manages the list from Terminal; `allow` and `reset` ask for Touch ID.
- **TLS name check**: an HTTPS connection to an allowed address that names a site that isn’t allowed on the same CDN is cut, and “Allow” offers that name. It’s an extra check, not a complete one (QUIC and some browsers aren’t covered: see `docs/SECURITY.md`).
- **macOS VMs**: they get the controlled network too, but with an empty list: macOS can’t reach Apple services (activation, updates, App Store, iCloud) until you allow them. If Setup Assistant stops at activation, add `albert.apple.com` or turn off the controlled network for Setup Assistant.
- VMs created or changed with this version don’t open in earlier versions of Nido.

### Nido Guest Tools 1.4.0
- The Mac downloads the Ollama archive (pinned version and SHA-256) and sends it into the VM (`--archive-stdin`): the VM never contacts GitHub. The AI view shows the download on the Mac, with Cancel.
- The archive stays in `~/Library/Caches/Nido/ollama`; old versions aren’t deleted automatically.
- The clock of new VMs syncs with `time.cloudflare.com`.
- To install Ollama in an existing VM, you need Guest Tools 1.4.0: reinstall them from the VM’s settings.

## [0.4.0] – 2026-10-27

### macOS VMs
- **Create a macOS VM from an IPSW file** of your choice (Nido downloads nothing and leaves the file untouched): in the New VM wizard or with `nido create --ipsw`. Before creating any file, Nido checks that the image suits this Mac.
- Installation takes 4 to 20 minutes, depending on the Mac and the disk, with progress and Cancel; if it’s interrupted, no half-made VM is left behind.
- The VM window shows the macOS screen. Closing the window should leave the VM running (not yet verified).
- **Terminal Access**: a panel guides you through turning on Remote Login and authorizing your key; **Type in VM** types the command into the guest’s Terminal (without pressing Return). Then `nido ssh` signs in with the account you entered when creating the VM. Tested live with macOS 26.6.2 (German keyboard): the command uses `"$HOME"` instead of `~`, which on some keyboards needs a dead key.
- Suspend, snapshots of a stopped VM, restore and clone also work for macOS (tested with a real IPSW); snapshots of a running VM from the app aren’t verified yet; a clone gets a new identifier and shows the steps to take once in the copy (SSH host keys and computer name).
- Shared folders (read-only by default, in `/Volumes/My Shared Files`) and audio output are set up but not yet verified in the guest. No shared clipboard or microphone.
- Guest Tools, the monitor, provisioning, Ollama, the AI bridge and VM templates remain Linux-only.

### Linux and the App
- An interrupted first boot of a Linux VM no longer leaves it without SSH access: missing host keys are regenerated at every start.
- If you quit Nido during the first minute of a first boot, the app warns you.
- `nido list` shows the SYSTEM column.

## [0.3.1] – 2026-10-26

### Chat with Local Models
- Web links in replies open in the browser; addresses that hide their destination, addresses that point to the Mac itself and any other kind of address stay plain text.
- Each reply shows the model that wrote it.
- **Clear Chat** asks for confirmation before the conversation is lost.
- If Ollama is stopped, the chat tells you to start it with **Start**.

### Security and Reliability
- The AI bridge closes with the VM: when you stop or suspend the VM, Hugging Face requests in progress are canceled right away and use no more budget.
- Hugging Face errors reach the VM without any of your account data: only the code and a fixed explanation.
- Each VM’s SSH key is tied to the VM, not to its address: if the address changes, Nido requires the same key.
- Bridge connections that are waiting no longer tie up threads on the Mac.

### Nido Guest Tools 1.3.0
- The services in the VM run with tighter system restrictions.
- Updates remove the files the new version no longer uses.
- A stopped Ollama stays stopped even after the VM restarts, until you start, restart, reinstall or update it.
- Reinstall the Guest Tools from the VM’s settings to get them in existing VMs.

## [0.3.0] – 2026-10-26

### Chat with Local Models
- Replies show Markdown formatting: **bold**, *italic*, `code`, lists, headings, quotes and code blocks.
- Replies come in without flicker and the conversation follows them; if you scroll up, it stays where you are and **Go to End** appears.
- **Copy** puts a reply on the clipboard, exactly as the model wrote it.
- Below each reply: how long it took and how many tokens per second the model generated.
- You see right away when the model is preparing its reply; **Stop** (or Esc) stops it.
- The chat stays in the VM and in memory: Nido doesn’t save it on the Mac, and Ollama can’t be reached from outside.

### AI in VMs
- New Debian VMs ready to go: essential packages and Nido Guest Tools at first boot.
- Ollama and the models you choose install in the VM with one click, with verified versions and checksums.
- VM monitor: CPU, memory, disk and alerts, read from the VM without the network.
- Optional AI bridge to Hugging Face: the token stays in the Keychain, never in the VM; token and request limits for each VM, and a log with no content.
- VM templates: save a VM as a template and create new VMs from it.

### Virtual Machines
- Snapshots, suspend and resume with the memory state.
- Clone a stopped VM.
- Shared folders: none by default, read-only unless you choose otherwise, revocable at any time, even while the VM is running; clones and templates don’t inherit them.
- Rosetta to run x86-64 programs in Linux VMs.
- A warning when the memory of running VMs exceeds what the Mac can give, and automatic restart of a VM that hangs on a kernel panic.

### Terminal
- `nido --version`, `nido template` and `nido create --from-template`.

### Fixes
- Changes to a VM’s configuration made at the same time from the app and from Terminal no longer undo each other.
- The AI bridge frees its connections when the Mac closes its end (Guest Tools 1.2.1: reinstall them in existing VMs).

## [0.2.0] – 2026-10-23

### First Version of the App
- VM library with live status.
- New VM wizard for Debian VMs.
- VM window with screen, serial console, pause and resume.
- VM settings and Nido settings.

## [0.1.0] – 2026-10-23

### The `nido` Command
- `nido create`, `list`, `start`, `stop`, `ip`, `ssh` and `delete`.
- Debian images downloaded only from approved sources and verified with SHA-512.
- Access to VMs with an SSH key only.
