# Exploration: Windows VMs (#31)

Status: exploration only, nothing shipped. Written on 2026-12-10 from public sources; nothing here was booted on a Mac. Points marked *unverified* come from a single secondary source.

## The two ways

### 1. Virtualization.framework (what Nido uses)

Apple supports two kinds of guest: macOS (`VZMacOSBootLoader`) and Linux (`VZLinuxBootLoader`, or any OS that boots from `VZEFIBootLoader`). Windows 11 on Arm is a UEFI OS, so `VZEFIBootLoader` can reach Windows Boot Manager. Apple's answer on the developer forums for macOS 15 is still that Windows 11 "isn't supported". What stands in the way, as reported:
- **CPU performance counters.** Windows expects a PMU. A 2026 write-up says Virtualization.framework emulates one only behind a hidden (private) switch, and that Windows doesn't boot without it (*unverified*). A private switch can disappear in any macOS update and doesn't belong in a notarized release.
- **Display at boot.** Apple's UEFI offers no graphics output that Windows Boot Manager accepts. The same write-up adds a small UEFI driver of its own (*unverified*). After boot, Windows has no driver for Apple's virtio-gpu, so the screen is a basic framebuffer: no 3D, fixed or limited resolutions.
- **Drivers.** Disk, network and balloon need Red Hat's `virtio-win` drivers for ARM64. They exist, and they are what QEMU/KVM users install. They must be loaded during setup.
- **TPM 2.0 and Secure Boot.** Windows 11 requires TPM 2.0. Virtualization.framework has no TPM device, so setup needs the documented `LabConfig` bypass. Whether Apple's EFI store can hold Microsoft's Secure Boot keys is *unverified*.
- **Guest tools.** No clipboard, no time sync, no resize, no clean shutdown from the host until a Windows guest agent exists. Nido's Guest Tools are Linux-only, and Nido Agent is macOS-only.
- **Licence.** Microsoft names Parallels Desktop and VMware Fusion as the authorized ways to run Windows 11 on Apple silicon (support article "Options for using Windows 11 with Mac computers with Apple M1, M2, and M3 chips"). A Windows VM in Nido would run on the user's own licence, without that status.

### 2. A separate process (QEMU with Hypervisor.framework)

QEMU on Apple silicon (`-accel hvf`), as UTM does, boots Windows 11 on Arm with EDK2 firmware, `ramfb` for the display, `virtio-win` drivers and a software TPM (`swtpm`). It works today. For Nido it would mean:
- **A second VM engine.** Snapshots, suspend, the controlled network, USB, sound, shared folders and the monitor would all need a second implementation against QEMU's monitor protocol.
- **New code to ship and trust.** QEMU and `swtpm` are large C programs under GPL-2.0, against Nido's "no external dependencies" rule (`gvproxy` is the one exception, small and pinned). Nido would have to ship them with their sources and keep them patched. Their device models become the guest's attack surface, where today it is Apple's.
- **Another entitlement profile.** `com.apple.security.hypervisor` for the QEMU binary, signed and notarized inside the app.

## Cost compared

| | Virtualization.framework | QEMU + HVF |
|---|---|---|
| Works today | only with a private switch (*unverified*) | yes |
| Ships in a notarized release | no (private API) | yes |
| Graphics | basic framebuffer | `ramfb`, basic, no 3D |
| Reuses Nido's features | most of them | almost none |
| New dependencies | none | QEMU, `swtpm`, EDK2 |
| Upkeep | breaks when Apple changes the switch | QEMU security updates |

## Recommendation

**Not now.** Neither way fits "native, isolated, default offline" today:
- the framework way depends on private API;
- the QEMU way is a second product inside Nido.

Revisit if Apple documents Windows guests or a public PMU option in Virtualization.framework. Then the work is:
1. A UEFI install flow like the Linux ISO one, with `virtio-win` on a second ISO and the TPM bypass in an answer file.
2. A small Windows guest agent for shutdown, time and resize.
3. A note that Microsoft doesn't list Nido among the authorized solutions.

Until then, the README can point to the authorized products for Windows.

Sources:
- Apple Developer Forums thread 784051 (Windows 11 and Virtualization.framework).
- Microsoft support article a255f612-2949-4373-a566-ff6f3f474613 (Windows 11 on Apple silicon Macs).
- virtio-win Knowledge Base, "Windows arm64 VM using qemu".
- QEMU documentation (`ramfb` and virtio-gpu with Windows' GOP).
- A 2026 write-up on Windows 11 on Virtualization.framework, reposted on LinkedIn (secondary, *unverified*).
