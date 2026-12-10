# USB device passthrough: the entitlement (#14)

Status: **built** (#14): `nido usb`, Settings › Sharing › USB devices, and the USB button of a
Linux VM's window. The rest of this note is how it got there.

Previous status: **entitlement available, feature not built yet**. macOS 27 has the API. It needs a
restricted entitlement, which Nido now has through a provisioning profile (see "Unblocked"
below). This note says what the API is, what blocked it, and how it was unblocked.

Checked on 2026-12-10 with the macOS 27.2 SDK (Xcode's `MacOSX.sdk`) on macOS 27.2.1.

## The API

- **Virtualization**: `VZUSBPassthroughDeviceConfiguration` and `VZUSBPassthroughDevice`, both
  `API_AVAILABLE(macos(27.0))`. A configuration is made from an `AAUSBAccessory`
  (`initWithDevice:`).
  - In a `VZUSBControllerConfiguration`, the device is captured when the VM starts.
  - On a running VM, `-[VZUSBController attachDevice:completionHandler:]` captures it, and
    `detachDevice:completionHandler:` gives it back. Both must be called on the VM's queue.
  - The headers don't limit it to one guest: it goes through the XHCI controller, which Linux
    and macOS guests both have.
- **AccessoryAccess** (a new framework in macOS 27) provides the `AAUSBAccessory`:
  - `AAUSBAccessoryManager.sharedManager` registers a listener (`registerListener:withMatchingCriteria:completionHandler:`);
    the completion handler receives the accessories already connected, and the listener receives
    later connections and disconnections;
  - `AAUSBAccessory` has `registryID` and its descriptors, an `openWithServiceQueue:` for
    exclusive access, and an XPC representation (`createXPCRepresentation`,
    `initWithXPCRepresentation:`) to pass it to another process of the same application.

`AAUSBAccessoryManager.h` sets two conditions:

> As `AAUSBAccessoryManager` presents UI on behalf of your application, only use it from an
> ordinary application, that is, one that appears in the Dock.
> Sign your application with the `com.apple.developer.accessory-access.usb` entitlement.

## The experiment

A throwaway app bundle (`USBProbe.app`, an `NSApplication` with the regular activation policy)
calls `registerListener` with no criteria and writes the result to a file. It was signed twice
with Nido's Developer ID Application certificate and the hardened runtime, without a
provisioning profile:

| Signature | Result |
|---|---|
| `com.apple.security.virtualization` only | runs; `registerListener` fails: `AAErrorDomain` code 1, "Unable to communicate with service." |
| plus `com.apple.developer.accessory-access.usb` | doesn't start: `open` reports "Launchd job spawn failed" (POSIX error 163); run directly, the process is killed at once (exit status 137, SIGKILL) |

The only difference between the two is the entitlement. A `com.apple.developer.*` entitlement
that kills the process at launch is a restricted one: macOS starts the app only if a
provisioning profile, issued by Apple for the team and the app's bundle ID, allows it. Nido has no
provisioning profile (`Nido.app/Contents/embedded.provisionprofile` doesn't exist). Its
signature carries only `com.apple.security.virtualization`.

## What it would take

1. **The entitlement**: add the USB accessory capability to Nido's App ID on the Apple Developer
   site (Nido's team), if Apple offers it for Developer ID distribution. Then make a
   Developer ID provisioning profile and embed it in `Nido.app`. The sandbox isn't required by
   any of the headers read here. This step needs the account owner; it can't be checked from
   this Mac.
2. **Where the code runs**: only the app can talk to `AAUSBAccessoryManager` (it must be in the
   Dock), so the `nido` CLI can't list or capture devices by itself.
   - A VM started by the app: the app captures the device and attaches it through the session's
     `VZUSBController`.
   - A VM started by `nido start`: the app would pass the `AAUSBAccessory` to that process over
     XPC (`createXPCRepresentation`). The header allows this only for a "worker process" of the
     same application, and whether `nido` counts as one is untested. The simpler rule is to offer
     passthrough only for VMs running in the app, and have the CLI say so.
3. **Then the ticket as written**: one device for one VM, chosen explicitly and never kept in
   `config.json` (nothing is passed through at the next start), detached on request or when the
   VM stops. Tests run with a fake device list. On macOS 26 the feature isn't shown, and the CLI
   says it needs macOS 27.
4. **`SECURITY.md`**: a captured device is under the guest's full control. The guest can:
   - read and write a USB stick;
   - send any command to a serial adapter;
   - reflash a device's firmware if the device allows it.

   The Mac loses the device until it is detached.

## Unblocked (2026-12-10)

Step 1 is done, in this order:

1. On the Apple Developer site, the explicit App ID `io.gitlab.pichierri.Nido` ("Nido", team
   `<TEAM_ID>`) was registered with the **Claim USB Accessory** capability. The site shows the
   capability's entitlement as `com.apple.developer.accessory-access.usb`; it carries no
   "Provisioning support required" note.
2. A **Developer ID** provisioning profile, "Nido Developer ID", was made for that App ID and
   the Developer ID Application certificate. `security cms -D` shows in it:
   - `com.apple.application-identifier` = `<TEAM_ID>.io.gitlab.pichierri.Nido`;
   - `com.apple.developer.accessory-access.usb` = true;
   - `ProvisionsAllDevices` = true.
3. The same probe binary got the bundle ID `io.gitlab.pichierri.Nido`, the profile as
   `Contents/embedded.provisionprofile`, and these entitlements:
   - `com.apple.application-identifier`;
   - `com.apple.developer.team-identifier`;
   - `com.apple.developer.accessory-access.usb`;
   - `com.apple.security.virtualization`.

   It was signed with the Developer ID and the hardened runtime. Result: it starts, and
   `registerListener` succeeds ("register ok"). It found 0 accessories, with no USB device
   connected.

The profile isn't kept in the repository: like the certificate, it stays with the account owner,
and the build embeds it when it is present.

## A USB stick in a Linux VM (2026-12-10)

Same signed probe, plus a Debian 13 VM with one `VZXHCIControllerConfiguration`. The test device
was a 125 GB "USB Flash Disk" (vendor 0x21c4, product 0x3000) with one exFAT volume.

What happened, in order:

1. **macOS decides which app gets the device, not the app.** `registerListener` found no
   accessories. The device was plugged in and mounted on the Mac. The user then picked "Use with
   <app>" in the system agent *Virtual Machine Accessories*
   (`AccessoryAccess.framework/Resources/Virtual Machine Accessories.app`, an `LSUIElement`).
   macOS then ejected the volume, and the listener got `usbAccessoryDidConnect`. The assignment
   persists across launches of the same app: the next launches got `connect` without the user.
2. **The Debian cloud kernel has no USB.** `linux-image-cloud-arm64` (6.12) is built with
   `# CONFIG_USB_SUPPORT is not set`. The guest sees the XHCI controller (PCI `106b:1a06`, class
   `0c0330`) with no driver, so an attach succeeds on the Mac side and nothing appears in the
   guest. With `linux-image-arm64` (the generic kernel) instead, `usb-storage` binds. UAS is
   refused: "USB controller … does not support streams".
3. **The medium arrives ejected.** `lsblk` shows `sda 0B usb … USB Flash Disk`, and the kernel
   log says "Media removed, stopped polling". This is the eject from step 1. `eject -t /dev/sda`
   in the guest loads it: `sda 116.5G`, `sda1 exfat Public`.
4. **Detach** (`VZUSBController.detach`) succeeds, and `sda` leaves the guest. The device doesn't
   go back to the Mac: AccessoryAccess reports `disconnect`, then `connect` again with a **new
   `registryID`**, still assigned to the app. It returns to the Mac, mounted again at
   `/Volumes/Public`, when the app quits (or when the user reassigns it in the agent).
5. **A guest that stops** releases the device the same way (disconnect, connect with a new ID). A
   later `detach` fails with `VZErrorDomain` 30004, "The USB device is not currently attached to
   this controller."
6. An XHCI controller doesn't block save and restore: `canSaveRestore` still holds with
   `usbControllers` set.

What this means for the design:

- Nido lists what macOS has assigned to it. It can't grab a device. Its UI points the user to
  the system agent for that.
- A device is identified by vendor, product and serial (from `deviceDescriptorData`), not by
  `registryID`, which changes at every reconnect.
- The guest needs a kernel with USB. `nido usb on` and Settings › Sharing say so: a Debian VM
  needs `linux-image-arm64` and the `linux-image-*cloud*` packages removed (with the same version
  installed, GRUB boots the cloud kernel first). A stick that shows as 0 B needs `eject -t` in the guest.
- The VM's machine needs its XHCI controller from the start: passthrough is offered only for
  VMs that were started with one.

## How Nido does it

- `VMConfig.usbPassthrough` (`nido usb on|off`, Settings › Sharing): a stopped Linux VM gets one
  empty XHCI controller from its next start. It is part of the state hash, and refused while the
  VM is suspended.
- `nido create --usb` (#33) sets the same flag on a new cloud-image VM. For Debian on Apple
  silicon, the seed also writes `/usr/local/sbin/nido-usb-kernel` (`GuestUSBKernel`). cloud-init
  runs it once at the first boot, after the packages. It installs `linux-image-arm64` from the
  Debian mirror (on the base list), answers `linux-base`'s question about removing the running
  kernel beforehand, and purges `linux-image-*cloud*`. `power_state` then reboots the guest, only
  if the running kernel's file is gone: a failed install leaves the cloud kernel and no reboot.
  Checked on 2026-12-10 with a new Debian 13 VM: 100 s after `nido start` the guest ran
  `6.12.121+deb13-arm64`, the cloud kernel was gone, `xhci_hcd` was bound and `usb1`/`usb2` were
  listed. VMs that didn't ask for USB keep the cloud kernel. Existing VMs still get the command to
  run by hand from `nido usb on`.
- `USBPassthroughHub` (NidoCore) keeps the devices macOS gave to Nido and the VM holding each. It
  lives in memory only. A device goes to one VM at a time; a VM that stops releases its devices.
  Before a suspend or a live snapshot, every device of the VM is detached.
- In the app, `USBPassthroughService` listens to AccessoryAccess, which is weak-linked: the app
  still runs on macOS 26, where the feature is hidden. It attaches through the VM's
  `VZUSBController` and serves `nido usb list|attach|detach` over `nido-agent/usb.sock`.
- `scripts/build-app.sh` embeds the profile, and adds the entitlement and the two identifiers,
  only when everything matches: the signing identity's certificate is in the profile, plus the
  team, the App ID, the entitlement and the expiry. Otherwise the app is built as before, with
  only the virtualization entitlement.

## Checked in Nido (2026-12-10)

The steps ran on macOS 27.2.1 with the Release build, which embeds the profile. The VM was a Debian
13 VM with `linux-image-arm64`.

1. `nido usb on usb-probe`, then the VM started in the app.
2. The USB Flash Disk was given to Nido in Virtual Machine Accessories.
3. The stick was attached from the window's USB button. The guest kernel logged it, and `lsblk`
   showed `sda` 116.5G with `sda1` exfat "Public" after `eject -t`.
4. `nido usb detach` removed `sda` from the guest. `nido usb list` showed the stick as free.
5. The stick was attached again with `nido usb attach`, then the guest powered off. The hub
   released the device, and the VM was no longer listed as a receiver.
6. Nido quit, and the stick was back on the Mac at `/Volumes/Public`.

## Ubuntu and Fedora guests (#34)

Checked on 2026-12-10 on new VMs made from the catalog's cloud images with `nido create --usb`.
On each one, after the first boot, the checks were:
- the running kernel;
- whether `xhci_hcd` was bound to the XHCI controller;
- the USB root hubs (`usb1`, `usb2`);
- whether `modinfo` finds the common drivers, and the kernel's config.

No stick was attached: the hubs and drivers are what a device needs to show.

| Guest | Kernel | Out of the box | Missing | Hint |
|---|---|---|---|---|
| Debian 13 | `linux-image-cloud-arm64` | nothing (`CONFIG_USB_SUPPORT` off) | all of USB | install `linux-image-arm64`, purge the cloud kernel (or `nido create --usb`, #33) |
| Ubuntu 26.04 | `7.0.0-38-generic` (`linux-image-virtual`) | XHCI (built in), `usb-storage`, `uas`, `usbhid`, `cdc_acm`, `ftdi_sio`, `snd-usb-audio` | nothing | none |
| Ubuntu 24.04 | `6.8.0-147-generic` (`linux-image-virtual`) | XHCI, `usb-storage`, `uas`, `usbhid` | `cdc_acm`, `ftdi_sio`, `snd-usb-audio` | `sudo apt install linux-modules-extra-$(uname -r)` (on `ports.ubuntu.com`, in the base list) |
| Fedora 45 | `7.2.11-300.fc45.aarch64` (`kernel-core`, `kernel-modules-core`) | XHCI and `usbhid` (built in), `usb-storage`, `uas`, `cdc_acm` | `ftdi_sio`, `snd-usb-audio` | `sudo dnf install kernel-modules` (`dnf repoquery --file` names it for both) |

`nido usb on` and Settings › Sharing show the hint of the VM's distribution (`USBKernelHint`):
- Debian: the generic-kernel command;
- Ubuntu 24.04 and Fedora 45: the package for serial adapters and USB sound;
- Ubuntu 26.04 and VMs made from an installer ISO: nothing.

## VMs started with `nido start` (#32)

Status: **not possible without changing who runs the VM.** `nido usb attach` on a VM started
with `nido start` keeps refusing with "isn’t running in the Nido app". Checked on 2026-12-10
against the macOS 27.2 SDK headers and the experiments above; no new device test was needed,
because each of the three conditions below fails on its own.

1. **The process that receives the device must be the app's.** `AAUSBAccessory` can leave the app
   only as an XPC representation: the header says it is "passed to an XPC service over an XPC
   connection", and `openWithServiceQueue:` speaks of "another worker process of this client
   application". `nido start` is neither:
   - it is launched by a shell, so its responsible process is the terminal, not Nido;
   - it has no XPC connection to the app (no Mach service is registered, and the CLI's Unix socket
     can't carry an `xpc_object_t`).
2. **The receiving process needs the entitlement.** Without `com.apple.developer.accessory-access.usb`,
   AccessoryAccess refuses even to list devices ("Unable to communicate with service.", the first
   experiment above). Nothing suggests the decoding side or Virtualization's capture checks less.
   The ticket keeps that entitlement in the app only.
3. **The CLI can't carry the entitlement anyway.** A restricted entitlement works only with a
   provisioning profile in the signed bundle; with an ad hoc or profile-less signature the process
   is killed at launch. `Contents/Helpers/nido` is a bare executable, with no bundle of its own to
   hold a profile.

What would make it possible, if it is ever wanted:

- **The app runs the VM.** `nido start --app <vm>` would ask the running app, over its existing
  socket in `nido-agent/`, to open the VM in a window. USB then works as for any VM in the app.
  This is small, but the VM's life is then the app's: quitting the app stops it.
- **An XPC service inside `Nido.app`** that runs VMs. `nido start` would become its client. The
  service, launched by launchd as part of the app, is a worker process of the app and can carry
  the entitlement through the app's profile. It is a large change: the VM moves out of the CLI's
  process, with its signals, console, logs and lock.

Neither is built. The second also changes the model "one `nido start` process per VM", which
`SECURITY.md` and the bundle lock rely on.
