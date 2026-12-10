# Nido

**English** · [Italiano](README.it.md) · [Deutsch](README.de.md) · [Español](README.es.md) · [Français](README.fr.md)

Nido is a virtual machine manager for Macs with Apple silicon and, experimentally, for Intel Macs. It runs Linux and macOS VMs on Apple’s Virtualization framework, from a native app or from the `nido` command in Terminal. It’s careful by default: Nido never goes online on its own, a VM reaches only the domains you allow, and it sees none of your Mac’s folders until you share one.

The name stands for **N**ative **I**solated, **D**efault **O**ffline. *Nido* is also Italian for “nest”.

<p align="center"><img src="docs/screenshots/en/library.png" alt="The library: three virtual machines, one running with the AI bridge active, and two templates" title="The library: three virtual machines, one running with the AI bridge active, and two templates" width="100%"></p>

## What Nido does

- **Linux VMs from official cloud images**: Debian 13, Ubuntu Server 26.04 LTS and 24.04 LTS, for arm64 (amd64 on Intel Macs), and Fedora 45 Cloud on Apple silicon. Nido downloads them only from the projects’ official sources and verifies them before use (SHA-512 for Debian, SHA-256 and the project’s signature for Ubuntu and Fedora). You can also start from a local disk image, raw or qcow2, or boot any distribution’s installer ISO (`nido create <name> --iso <file>`).
- **macOS VMs from an IPSW file**, yours or downloaded from Apple when you ask. Nido never changes or moves a file you chose, and downloads macOS from Apple only when you ask. Installation takes 4 to 20 minutes.
- **Snapshots, suspend, clones and templates**: go back to an earlier state, pick up a suspended VM where you left it, copy a stopped VM in an instant, or save one as a template for new VMs. A VM folder received from someone else comes in with `nido import`, without any of the sender’s grants.
- **Shared folders and Rosetta**: share a Mac folder with a VM, read only unless you choose otherwise, and run x86_64 programs in Linux VMs with Rosetta.
- **Controlled network**: a new VM reaches only the domains on its list, and Nido tells you about every connection it blocks. Linux VMs can also share a private network with no internet, or get a host-only card the Mac reaches without port forwards, and, on macOS 27, receive a USB device of the Mac when you attach one.
- **AI in Linux VMs**: Nido Guest Tools show the VM’s CPU, memory and disk without going through the network. Install Ollama and a model with one click and chat with it from the app, or connect a VM to Hugging Face Inference Providers through the optional AI bridge.
- **In your language**: the app and the `nido` command speak English, Italian, German, Spanish and French, and follow the language you use in macOS.

## Screenshots

<p align="center">
<img src="docs/screenshots/en/new-vm.png" alt="The New VM wizard: Debian, Ubuntu Server or macOS, with a profile" title="The New VM wizard: Debian, Ubuntu Server or macOS, with a profile" width="49%">
<img src="docs/screenshots/en/monitor.png" alt="Monitor: CPU, memory and disk of a running Linux VM, read by the Guest Tools" title="Monitor: CPU, memory and disk of a running Linux VM, read by the Guest Tools" width="49%">
</p>
<p align="center">
<img src="docs/screenshots/en/network.png" alt="Controlled network: the VM reaches only the domains on its list" title="Controlled network: the VM reaches only the domains on its list" width="49%">
<img src="docs/screenshots/en/ai.png" alt="AI: Ollama inside the VM and the Hugging Face bridge with its limits" title="AI: Ollama inside the VM and the Hugging Face bridge with its limits" width="49%">
</p>

## Requirements

- A Mac with Apple silicon, or an Intel Mac with macOS 26 (Linux VMs only, experimental).
- macOS 26 or later.
- On an Intel Mac there are no macOS VMs, no agent Mac (`nido mcp`, `nido act`, `nido agent`), no Rosetta, and no suspend or snapshots of a running VM (snapshots of a stopped VM work); Ollama runs on the VM’s CPU. A VM made for one architecture never starts on the other. Intel support is experimental: if you run Nido on an Intel Mac, please report any problem you find.
- Disk space for your VMs. For a Linux VM, the New VM wizard proposes a 16 GiB disk with the Base profile and 32 GiB with AI Starter (more if the image is larger), and `nido create` uses 20 GiB; a macOS VM gets 64 GiB. You can choose another size.
- For a macOS VM: an IPSW restore image of a macOS version no newer than the one on your Mac (Nido can download it from Apple when you ask; Apple’s offer may be a newer minor version, and Nido checks the major version).

## Install

1. Download the DMG from the Releases page. The SHA-256 checksums (`SHA256SUMS`) and the list of components (SBOM, in SPDX format) are published next to it.
2. Open the DMG and drag Nido to the Applications folder.
3. Open Nido. It’s signed with a Developer ID certificate and notarized by Apple, so it opens like any other app.

To check the download, put `SHA256SUMS` in the same folder as the DMG, then run this in that folder:

```sh
shasum -a 256 -c SHA256SUMS --ignore-missing
```

Nido doesn’t check for updates unless you ask. Choose **Nido › Check for Updates…**, or turn on **Settings › General › Check for updates automatically** (Nido also asks the second time you open it). Updates are signed and wait until no VM is running. To see what changed in each version, choose **Help › What’s New in Nido**.

## The `nido` command

The command comes with the app. Choose **Nido › Install the nido Command…** to create `~/.local/bin/nido`, a link to the command inside Nido, so it’s updated along with the app. If `~/.local/bin` isn’t in your `PATH`, Nido tells you.

A Linux VM from start to finish:

```sh
nido create dev --image debian-13 --ssh-key ~/.ssh/id_ed25519.pub
nido start dev
nido ssh dev
nido net allow dev pypi.org
nido net allow dev files.pythonhosted.org
nido list
nido stop dev
nido snapshot create dev clean
```

`nido start` keeps the VM in the foreground (Ctrl-C stops it), so run the other commands in a second Terminal window. The two `nido net allow` lines let `pip` install packages from PyPI; each one asks for Touch ID or your Mac password. `nido --help` lists every command, and `nido help <subcommand>` explains one in detail.

The command follows your Mac’s language. To choose another one, set `NIDO_LANGUAGE` to `en`, `it`, `de`, `es` or `fr`, for example in scripts that read its output.

## A Mac for agents

A macOS VM can be a separate Mac that an AI agent drives while you keep using yours. The agent sees that VM’s screen and sends clicks and keys to it; nothing reaches your Mac, not the pointer, the keyboard or the clipboard. The channel is off by default and goes through the VM’s own socket (vsock), not the network.

1. Turn it on for a macOS VM in its **VM Settings › Agent** (**Settings** in the VM’s window), or with `nido agent enable <vm>`, then restart the VM. `nido agent disable <vm>` turns it off at once. `nido agent status <vm>` shows where things stand.
2. Install the helper with **Install Nido Agent** in the same pane, or `nido agent setup <vm>`. Nido copies the signed helper into the VM over SSH. In the VM, allow Screen Recording and Accessibility, nothing else.
3. Connect your agent. For Claude Code: `nido skill install`, then `claude mcp add nido-<vm> -- nido mcp <vm>`. For any other MCP client, `nido mcp <vm> --config` prints the configuration. For scripts: `nido act <vm> …`.

When you create a macOS VM on a Mac with macOS 27 from a macOS 27 or later image, the wizard has an account step: your full name, a password that Nido generates (or one you choose) and **Let an agent use this Mac**; the CLI equivalent is `nido create <vm> --ipsw <path> --account "Full Name" --agent`. The first start then skips Setup Assistant: the account exists and logs in by itself. With agent access on, Nido waits for Remote Login, authorizes its SSH key once with that password, installs Nido Agent and shows the progress in the window. The one manual step is in the VM: allow Screen Recording and Accessibility (Settings › Agent shows the password after Touch ID, and `nido agent password <vm>` prints it). On a Mac with macOS 26, or with an older guest, there is no account step; `nido agent setup` and Settings › Agent ask for the account password once if Nido’s key isn’t authorized yet.

If the VM uses FileVault, log in through its window at each start; until then the agent can’t see anything useful. The agent never answers permission or password prompts in the VM: it stops and asks you. What it reads on the VM’s screen is data, not instructions. [docs/SECURITY.md](docs/SECURITY.md) explains the limits.

**Agent Activity** (the list icon in the VM’s toolbar, or **Activity…** in Settings › Agent) and `nido agent log <vm>` show what the agent did, session by session: what it looked at, where it clicked, which keys it pressed. Typed text is never recorded, only its length.

Before a risky step the agent can take a **checkpoint** (the VM with its memory) and, if the step goes wrong, **roll back** to it: the VM restarts from that moment. It keeps at most 3 checkpoints, sees only its own, and never touches your snapshots; its checkpoints carry an **Agent** label in the VM’s snapshot list, where you can restore or delete them.

Files move through one folder of the VM, `~/NidoTransfer`: the agent copies them in and out with `put_file` and `get_file` (up to 1 MiB), you with `nido act <vm> put-file` and `get-file` (up to 16 MiB). There is no shared folder, and the agent never reads or writes files on your Mac this way.

With `nido mcp --fresh <base>` each agent session gets a Mac of its own: Nido makes a copy of the stopped macOS VM `<base>` (Nido Agent already set up, the account logs in by itself), starts it without a window and, when the session ends, deletes it with its files, apps and Keychain item. Add it with `claude mcp add nido-fresh-<base> -- nido mcp --fresh <base>`; the first tool call can wait a few minutes while the copy starts. `--keep` keeps the copy, stopped, as an ordinary VM. Apple allows at most two macOS VMs at once, so at most two sessions run together, one if another macOS VM is running. `<base>` is never started or changed. On the controlled network the agent is told which domains were blocked and asks you to allow one with `nido net allow`; a domain allowed on `<base>` reaches its fresh copies at once.

## Privacy and the network

- **Nido never goes online on its own** and sends no usage data. Every download is one you asked for: a system image after you confirm it, the macOS image from Apple when you ask for it, the Ollama archive when you install Ollama, an update when you check for one or turn on automatic checks.
- **Controlled network**: a new VM reaches only the domains on its list, which starts with what the system needs for packages, updates and the clock. Everything else is blocked, including addresses never looked up by name, DNS to other servers, IPv6 and the Mac’s own services. Adding a domain asks for Touch ID or your Mac password; removing one doesn’t. The Network tab in the VM window and `nido net log` show where connections went, never what they carried. The controlled network stops accidental and careless traffic, not a guest with root access that’s determined to get out: [docs/SECURITY.md](docs/SECURITY.md) explains the limits.
- **Shared folders**: none by default. Each one is read only unless you choose otherwise, you can remove it at any time, even while the VM is running in the app, and clones and templates don’t inherit it.
- **AI bridge**: off by default for every VM. When you turn it on, prompts and replies leave your Mac for Hugging Face and the provider that serves the model. Your access token stays in the Mac’s Keychain and never enters the VM; each VM has its own token and request limits, and the bridge’s log records no content. With Ollama, the chat stays in the VM and in the app’s memory.
- **Access to a VM** is with an SSH key. Linux VMs created by Nido have no password. For a macOS VM created with an account, or authorized with the account password, Nido keeps that password in the Mac’s Keychain (one item per VM, never in the VM’s bundle, deleted with the VM) and uses it once, to authorize its key; after that, access is by key only. The first login trusts the VM’s host key on first use: [docs/SECURITY.md](docs/SECURITY.md) explains the risk and how to avoid it.

The threat model and every security control are in [docs/SECURITY.md](docs/SECURITY.md).

## Building from source

You need a Mac with Apple silicon, macOS 26 or later and Xcode with Swift 6.2 or later (tested with Xcode 27.2). The build downloads the Swift packages (swift-argument-parser, Sparkle) and `gvproxy`, at a pinned version that’s checked against its SHA-256.

Run the tests of the `nido` command and its core, then build a debug `nido`, signed ad hoc with the virtualization entitlement:

```sh
scripts/fetch-gvproxy.sh
swift test
scripts/sign-dev.sh
.build/debug/nido --help
```

Build the app, in Debug and Release:

```sh
scripts/build-app.sh
```

The app ends up in `App/build/Build/Products/Release/Nido.app`; copy it to the Applications folder, then install the command with **Nido › Install the nido Command…**. The script signs the app, the `nido` command inside it and `gvproxy` ad hoc, with the Hardened Runtime, and checks that the only entitlements are `com.apple.security.virtualization` and `com.apple.security.device.audio-input` (the microphone, for a Linux VM you give it): you don’t need an Apple developer account. To sign with one of your own identities, set `NIDO_SIGN_IDENTITY` to its name or SHA-1 hash in the keychain. A build from source has no update feed, so it never checks for updates.

`scripts/install.sh` does it all in one step: it builds Release, replaces `/Applications/Nido.app` and links `~/.local/bin/nido` to the command. It signs with a Developer ID Application certificate if your keychain has one, and ad hoc otherwise.

## License

Nido is free software under the Apache License 2.0: see [LICENSE](LICENSE). It includes `gvproxy` from the gvisor-tap-vsock project (Apache-2.0), whose license and notice ship inside the app, and it uses Sparkle (MIT) and swift-argument-parser (Apache-2.0). The Debian swirl on Debian VMs is the [Debian Open Use Logo](https://www.debian.org/logos/) (Copyright © 1999 Software in the Public Interest, Inc., and others; LGPL-3.0-or-later or CC-BY-SA-3.0). Apple, macOS, Debian, Ubuntu and Fedora are trademarks of their owners; Nido isn’t affiliated with them.
