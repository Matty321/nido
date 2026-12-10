# Encrypted disks for Linux VMs: design note (#13)

Status: **option B2 built** for new Linux VMs (#17, #18): `nido create --encrypt-disk` and the
Encrypted disk switch in the app; live snapshots flush the device first (#19); clones and
templates share the passphrase or get a new one (#20); the passphrase can be shown and entered
to move a VM (#21); a stopped Linux VM can be converted (#22). The note compares three ways to keep a copied `.nidovm` bundle
from exposing the guest's files, and ends with the recommendation and the tickets it needs. macOS VMs are out of scope: they already have FileVault inside the guest.

The threat is a **copy of the bundle that leaves the Mac's encrypted volume**. Examples: an
external disk, a backup that isn't encrypted, a synced folder, a file sent to someone else, or
another account with admin rights reading the files. It is not a running guest, nor a process of
the same user while the VM runs: those see the guest's files in every option.

All the experiments below were run on 2026-12-10, on an Apple silicon Mac with macOS 27.2.1 and
FileVault on. They used a throwaway Virtualization probe (a Swift program signed only with
`com.apple.security.virtualization`), the Debian 13 genericcloud image made by `nido create`
(8 GiB disk) and its `seed.iso`. Each number comes from a single run: it shows an order of
magnitude, not a benchmark.

## The options

### A. Encryption inside the guest (LUKS)

The guest encrypts its own disk with dm-crypt/LUKS2. Nido's bundle holds only ciphertext.

- **Setting it up**: cloud-init has no module that encrypts a disk (`disk_setup` and `fs_setup`
  partition and format only). The cloud images ship an unencrypted ext4 root (`vda1`, checked in
  the guest with `lsblk`). Converting it in place needs `cryptsetup reencrypt --encrypt
  --reduce-device-size …`, which starts **offline**: the man page of `cryptsetup-reencrypt`
  (cryptsetup 2.7.5 in Debian 13) says "If no active mapping is detected, it starts offline LUKS2
  reencryption", and the root file system is mounted while the guest runs. So the conversion needs
  an initramfs step at first boot, or Nido's own pre-encrypted image. Both are guest code that
  Nido would have to maintain for each distribution (Debian, Ubuntu, Fedora). A data disk, or a
  LUKS file for `/home`, is simpler but leaves the root (logs, `/etc`, `/var`) in clear.
- **Where the key lives**: Virtualization has no TPM device (no TPM type in the framework's
  headers), so the guest can't seal a key. The choices left:
  - a passphrase typed at every boot on the console;
  - a key that Nido keeps in the Mac's Keychain and sends at boot over virtio-socket, which needs
    an initramfs client in the Guest Tools;
  - a key file in the bundle, which defeats the purpose.
- **Snapshot, clone, template, suspend**:
  - snapshots and suspend work unchanged (the disk is ciphertext to the Mac);
  - a clone or a VM from a template keeps the same LUKS master key, until the guest runs
    `cryptsetup reencrypt`;
  - the saved state (`state.vzvmsave`) holds the guest's RAM, which includes the opened key.
    Apple's header (`saveMachineStateToURL:`) says that "each file is protected by an encryption
    key that is tied to the host on which it is created".
- **Speed**: the guest has the ARM AES instructions (`aes pmull sha2` in `/proc/cpuinfo`).
  `cryptsetup benchmark -c aes-xts-plain64 -s 512` gives 6542 MiB/s for encryption and
  6690 MiB/s for decryption, well above the disk.
  On a LUKS2 volume over a loop file in the guest:
  - sequential read was 1.6 GB/s, against 2.0 GB/s on the plain disk;
  - 4 KiB synced writes were 495 kB/s, against 477 kB/s on the plain disk.

  Sequential writes through the loop file aren't comparable (the loop file's own write was the
  slower one).
- **What breaks**: nothing in Guest Tools, shared folders (VirtioFS: the files live on the Mac)
  or Rosetta. Nido's first boot (cloud-init over SSH, the setup) waits for the unlock.

### B. An encrypted disk image on the Mac

The Mac encrypts the disk file. The guest sees a plain disk.

`diskutil image create blank --encrypt --stdinpass --format ASIF --size 9G --fs None enc.asif`
creates an AES-256 image (`diskutil image create blank` help: "Encrypt the disk image using
AES-256"). The file starts with the `encrcdsa` header, and `diskutil` creates it with mode
`0644`. Two ways were tried to give it to a VM.

**B1. The encrypted file as `VZDiskImageStorageDeviceAttachment`**: this doesn't work for Nido.

- `VZDiskImageStorageDeviceAttachment.h` says "Only RAW data disk images are supported". ASIF
  does work in practice: Nido's macOS VMs use it.
- With the encrypted file, `initWithURL:readOnly:cachingMode:synchronizationMode:error:` doesn't
  return. A `sample` of the process shows it waiting in DiskImages2's
  `-[DIClient2Controller_XPCHandler GUIAskForPassphraseWithEncryptionFrontend:usage:error:]`:
  macOS asks for the passphrase with a GUI dialog. The dialog belongs to `UserNotificationCenter`
  (title "Enter the password to access “enc.asif”", with a "Remember password in my keychain"
  checkbox). It stays on screen after the process that asked for it has ended: each of the four
  test runs left one open until `UserNotificationCenter` was quit.
- No API passes the passphrase. A VM started by `nido start` over SSH, or with no one at the
  screen, waits forever.
- Not tested: whether a passphrase saved through that checkbox avoids the dialog next time.

**B2. Attached by Nido, given as a block device**: this works.

1. Nido attaches the image with
   `diskutil image attach --stdinpass --noMount --nobrowse enc.asif`, giving the passphrase on
   stdin.
2. It opens `/dev/rdiskN` and passes the file handle to
   `VZDiskBlockDeviceStorageDeviceAttachment` (macOS 14+; Nido needs macOS 26).

Results of the experiment:

- The device belongs to the user who attached it: `crw------- <user> staff /dev/rdisk4`. It
  opened read-write **without root**. The header warns that disks are "typically only accessible
  by the `root` user unless permission is explicitly granted"; an attached image is the case
  where they are not root-only.
- Debian booted from it to `login:` with cloud-init's seed, and answered SSH.
- `validateSaveRestoreSupport` passes.
- The VM was paused, saved, the process ended and the image detached. The image was attached
  again on another node (`disk4` → `disk11`, with a RAM disk taking the old node). Then
  `restoreMachineStateFromURL:` and resume worked, and the guest kept running and writing.

Then, for this option:

- **Where the key lives**: a random passphrase per VM in the login Keychain, like the guest
  account passwords of the agent Mac (see `SECURITY.md`). The bundle alone is ciphertext. To
  open it on another Mac, the user needs the Keychain item, or the passphrase shown or exported
  once.
- **Snapshot**: the machine files are still files, so `clonefile` works. The snapshot of a
  stopped VM is taken with the image detached. A snapshot of a running VM must first flush the
  attached device: DiskImages2's `diskimagescontroller` may hold writes that the file doesn't
  have yet. Today's `fsync` of `disk.img` doesn't reach them. Checked in "Snapshots of a running
  encrypted VM" below: the flush is `DKIOCSYNCHRONIZECACHE` on the raw node.
- **Clone and template**: `clonefile` copies the ciphertext, so the clone keeps the same data
  key. A new passphrase for the clone is not enough: a passphrase protects the data key, it
  doesn't replace it (assumed from how encrypted images are built, not checked here; ticket 4
  checks it). A separate key needs a copy through two attached devices (source into a new
  encrypted image), which takes the full time of a copy, not a clone.
- **Suspend**: the saved state works (see above). The image must be attached again before the
  restore, and the device node may differ.
- **Speed**, with the probe and the same guest commands (`dd … oflag=direct` / `iflag=direct`):

  | Test in the guest | RAW file (`VZDiskImageStorageDeviceAttachment`, `.automatic` + `.full`) | Encrypted ASIF, block device (`.full`) |
  |---|---|---|
  | sequential write, 2 GiB, 4 MiB blocks | 735 MB/s | 493 MB/s |
  | sequential read, 2 GiB, 4 MiB blocks | 2.0 GB/s | 2.5 GB/s |
  | 4 KiB writes, `oflag=direct,dsync` | 477 kB/s | 454 kB/s |

  Copying the 8 GiB disk into the attached device on the Mac (`dd bs=4m`) took 5.5 s
  (1.56 GB/s).
- **Space**: writing the whole disk, zeros included, made the 9 GiB image allocate 11.5 GB:
  encrypted zeros aren't sparse. Nido must copy only the data ranges of the base image
  (`SEEK_DATA`/`SEEK_HOLE`) when it creates the VM.
- **What breaks**:
  - nothing in the guest: Guest Tools, shared folders and Rosetta don't see the difference;
  - on the Mac, the VM's start and stop now include attaching and detaching the image. A crash
    leaves the image attached, so the next start must find it and detach it.
  - while the image is attached, every process of the same user can read the plain disk through
    `/dev/rdiskN` (mode `0600`, owned by the user). That is the trust Nido already gives to
    same-user processes (see `SECURITY.md`), but now the disk is no longer only Virtualization's
    file.
  - `diskutil` creates the image with mode `0644`; Nido must set it to `0600` like `disk.img`.

### C. FileVault on the Mac

The Mac's data volume is encrypted (`fdesetup status`: "FileVault is On" on the test Mac).

- **Where the key lives**: in the Mac's Secure Enclave and the user's login password. Nido does
  nothing.
- **Snapshot, clone, template, suspend**: unchanged.
- **Speed**: no extra cost; it is already paid on every Mac with FileVault on.
- **What breaks**: nothing.
- **What it doesn't do**: it protects the Mac's disk when the Mac is off or the disk is taken
  out. A copy of the bundle on any other volume (an external disk, a backup without encryption,
  a synced folder, a file sent to someone) is plain. Another admin on the same Mac can read it
  too.
  That is exactly the threat of this ticket.

## Comparison

| | A. LUKS in the guest | B2. Encrypted ASIF, block device | C. FileVault |
|---|---|---|---|
| A copied bundle exposes the files | no, if the key isn't in the bundle | no | **yes** |
| Key | console passphrase, or Keychain + vsock client in the initramfs | Keychain (one per VM) | the Mac's login |
| Guest work | per-distribution initramfs or image | none | none |
| Snapshot | unchanged | works; running VM needs a flush to check | unchanged |
| Clone, template | same key unless the guest re-encrypts | same key unless copied through two devices | unchanged |
| Suspend | unchanged | works (checked, also on a new device node) | unchanged |
| Speed | about free | sequential writes about −33% here | free |
| Headless `nido start` | only with the vsock client | yes | yes |
| Existing VMs | conversion inside each guest | offline copy into a new image | nothing to do |

## Snapshots of a running encrypted VM (#19)

A live snapshot pauses the VM, saves its state, then clones `disk.img`. The saved state counts
every write the guest's disk acknowledged as done, so the clone must have them all.

**Experiment** (2026-12-10, macOS 27.2.1, Apple silicon), the way Virtualization writes: a 1 GB
encrypted ASIF image (`diskutil image create blank --encrypt --format ASIF --fs None`) attached
with `--noMount --nobrowse`, its `/dev/rdiskN` opened read-write. Each round writes 4 KiB of random
bytes with `pwrite` at a new offset, does one of three things, then clones the image file at once
(`cp -c`), attaches the clone with the same passphrase, and reads the offset back.

| After the write | Clones with the write (of 20) |
|---|---|
| nothing | 0 |
| `fsync` on the raw node | 0 |
| `ioctl(DKIOCSYNCHRONIZECACHE)` on the raw node | 20 |

`fcntl(F_FULLFSYNC)` on the raw node fails with `ENOTTY`. So the driver keeps acknowledged writes
until it is told to synchronize, and only the ioctl tells it.

**Decision**: a live snapshot of an encrypted VM sends `DKIOCSYNCHRONIZECACHE` on the attached
device after the state is saved and before `disk.img` is cloned (`MachineStateSaving.flushDisk`,
`AttachedEncryptedDisk.synchronize`). A failed flush leaves no snapshot and resumes the VM.
Snapshots of a stopped VM need nothing: the image is detached. Suspend stops the VM, and the
detach writes everything.

## Recommendation

Use **B2**: an encrypted ASIF image per VM, opt-in at creation, attached by Nido and given to
Virtualization as a block device, with a random passphrase in the login Keychain.

- It is the only option that protects a copied bundle without guest code for each distribution.
- It works the same for every Linux guest, ISO installs included.
- It needs no root and no new entitlement.
- Suspend and its restore work.

LUKS stays available to users who want the key inside the guest. FileVault stays the default
advice for everyone.

Tickets it needs:

1. **Create an encrypted Linux VM**:
   - `nido create --encrypt-disk` and the creation sheet;
   - an encrypted ASIF image instead of `disk.img`, mode `0600`, with a random passphrase in the
     Keychain under the VM's `id`;
   - the base image copied by data ranges into the attached device;
   - a new `config.json` key that names the format;
   - tests for the new key, and an older config that decodes unchanged.
2. **Start and stop**:
   - attach before the configuration is built, then `VZDiskBlockDeviceStorageDeviceAttachment`;
   - detach after the VM stops, in the CLI and the app;
   - at the next start, find and detach an image left attached by a crash (`hdiutil info` lists
     the attached images with their paths);
   - a missing Keychain item gives a clear error.
3. **Snapshots of a running encrypted VM**: find how to flush the attached device before
   `clonefile`, or refuse that kind of snapshot for encrypted VMs. Check by experiment, as in
   `DISK-CACHING.md`. Done: see above.
4. **Clone and template**: decide between a shared key (fast) and a new key (a full copy). Show
   the choice in `nido clone` and in the app. Done: both, shared by default (`--new-disk-key`,
   "New disk passphrase"); see `BUNDLE-FORMAT.md`, "Cloning".
5. **Moving a VM**: show or export the passphrase once, so that the bundle opens on another Mac,
   and document it. Done: `nido disk-key show|import` and Settings › General.
6. **Converting an existing VM**, while it is stopped: copy into a new encrypted image, then
   replace the disk. Done: `nido encrypt-disk` and "Encrypt Disk…"; refused with snapshots,
   which hold the disk unencrypted (see `BUNDLE-FORMAT.md`).
7. **Docs**: `BUNDLE-FORMAT.md` (the new key and the image) and `SECURITY.md`. The residual risk
   is the plain disk through `/dev/rdiskN` while the VM runs. Done: `BUNDLE-FORMAT.md` ("Contents",
   `diskFormat`, "Cloning", "Encrypting an existing disk") and `SECURITY.md` ("Data", the review
   checklist, "Residual risks (encrypted disks)").

Before ticket 1: test B1 once more with a passphrase saved in the Keychain. If Virtualization
then opens the encrypted file without a dialog, the attach step and the `/dev/rdiskN` exposure
go away, but headless starts must still be checked.
