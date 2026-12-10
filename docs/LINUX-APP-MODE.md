# Exploration: app mode for Linux (#29)

Goal: show single Linux app windows on the Mac desktop, each as its own Mac window, instead of the guest's whole screen in one window. Status: exploration only, nothing shipped. Written on 2026-12-10 from public documentation, as an original Nido design: no other product's implementation was studied. Points marked *unverified* were not tried.

## What Nido has today

A Linux VM made from an installer ISO has one virtio-gpu screen, shown by `VZVirtualMachineView` in one window. Cloud-image VMs have no screen at all. Virtualization.framework knows nothing about the guest's windows: it shows one framebuffer and sends keyboard and mouse events to it. Per-window display needs a channel through which the guest itself describes its windows.

## Ways to do it

### A. X11 over SSH to XQuartz (works today, nothing to build)

`ssh -X` from the Mac to the guest, with XQuartz installed on the Mac, opens each X11 app as a Mac window. It costs nothing in Nido. A note in the docs would be enough: `nido ssh <vm> -- -X`, then start the app.

Limits:
- X11 apps only (or Wayland apps through XWayland on a guest that runs it);
- no GPU, slow for anything animated;
- XQuartz is a separate download.

Exposure:
- `-X` (untrusted) limits what the guest's clients can do to the Mac's X server;
- `-Y` (trusted) lets any guest program read every X window and keystroke on the Mac's X server, so the note must say `-X`;
- nothing reaches native Mac apps, which don't use X11.

### B. RDP with RemoteApp (RAIL)

Microsoft's WSLg shows Linux app windows on Windows this way. Weston, the reference Wayland compositor, runs in the guest with its RDP backend. Microsoft's RAIL extensions send each window separately to the host's RDP client, which draws it as a native window. The RAIL work is being merged into upstream Weston, with FreeRDP fixes still pending.

On the Mac, a client must speak RAIL:
- Microsoft's Windows App supports RemoteApp from Windows servers; whether it accepts a Linux RAIL server is *unverified*;
- FreeRDP documents RemoteApp for its X11 client; its macOS client's RAIL support is *unverified*.

For Nido, the client would be its own code (FreeRDP's library, Apache-2.0) talking to Weston over vsock, so no network is involved.

Exposure:
- RDP's clipboard, drives and printers channels must stay off;
- a guest window can draw anything, including something that looks like a Mac dialog: windows must be clearly marked as the VM's (a badge or title prefix, Nido's colour);
- a large protocol parser enters Nido's process: a sandboxed helper process would contain it.

### C. Nido's own window protocol

A small agent in the guest, as a Wayland compositor plugin or a wlroots-based compositor:
1. it sends each window's frames (`ext-image-copy-capture`), title and size over vsock;
2. Nido draws one `NSWindow` per guest window and sends input back.

This gives full control and nothing borrowed, but it is the most work: a compositor component per desktop (GNOME and KDE don't load third-party plugins), input methods, HiDPI, popups and menus, drag and drop. The exposure is the same as B, minus the RDP parser.

## Cost compared

| | A. X11 over SSH | B. RDP RAIL | C. Own protocol |
|---|---|---|---|
| Work in Nido | a doc note | client, guest setup, window marking | guest compositor work and host windows |
| Guest needs | X11 or XWayland | Weston with RAIL (not yet upstream) | Nido's agent and compositor |
| GPU | none | software | software |
| New host-guest channel | SSH (exists) | vsock RDP | vsock |

## Recommendation

**Later, in two steps.**

1. **Now:** document A. It's free, uses the existing SSH channel, and the note can make `-X` (never `-Y`) the default.
2. **Later:** build B once Weston's RAIL support is upstream and in the distributions Nido ships (Debian, Ubuntu, Fedora). WSLg shows it can work at scale. Run the RDP client in a sandboxed helper, keep every RDP side channel off, and mark every window as the VM's.

C only if B stalls.

Sources:
- Microsoft, "WSLg Architecture" (Command Line blog, 2021).
- freedesktop.org Weston merge request 1667 ("Rebase RDP-RAIL support").
- FreeRDP wiki, "RemoteApp".
