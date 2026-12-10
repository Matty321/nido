// SPDX-License-Identifier: Apache-2.0

/// Errors raised by NidoCore.
public enum NidoError: Error, Equatable, Sendable {
    case invalidName(String)
    case invalidResources(String)
    case unsupportedSchema(Int)
    case alreadyExists(String)
    case notFound(String)
    case unsafePath(String)
    case alreadyRunning(pid: Int32)
    case notRunning(String)
    case downloadDeclined
    case hostNotAllowed(String)
    case checksumMismatch(expected: String, actual: String)
    case invalidPublicKey
    case processFailed(executable: String, status: Int32)
    case invalidSize(String)
    case downloadFailed(String)
    case privateKeyRejected
    case keyFileTooLarge
    case keyFileUnreadable(String)
    case keyPathNotPub(String)
    case leasesUnreadable(String)
    case notOnNetwork(String)
    case pidUnknown
    case ownedByApp(String)
    /// `nido share add|remove` on a VM that runs in the app: only the app can change its folders live.
    case vmRunningInApp(String)
    /// `nido stop` on a VM whose lock a maintenance command holds (snapshot, clone, share,
    /// rosetta, delete): it is not signalled (ruling R-M3A-24).
    case operationInProgress(String, pid: Int32)
    /// An operation that paused the VM failed (the first reason), and so did the resume after
    /// it (the second): the VM is left paused.
    case failedAndNotResumed(String, resumeError: String)
    case invalidShareName(String)
    case shareNameTaken(String)
    case shareNotFound(String)
    case sharedFolderRefused(String)
    case sharedFolderMissing(String)
    case vmMustBeStopped(String)
    /// A macOS guest was asked for on a Mac without Apple silicon (`HostPlatform.supportsMacGuests`).
    case needsAppleSilicon
    /// Suspending (saving the machine state) is not possible on this Mac (`HostPlatform.supportsSaveRestore`).
    case suspendUnavailable
    /// The VM was made for another architecture than this Mac's: it cannot start here.
    case wrongArchitecture(name: String, made: CPUArchitecture)
    /// `nido` runs translated by Rosetta: it must run natively.
    case translatedProcess
    /// Rosetta for Linux cannot run on this Mac (`RosettaState.unsupported`).
    case rosettaUnavailable
    /// Rosetta for Linux is supported but not installed (`RosettaState.notInstalled`).
    case rosettaNotInstalled
    /// A snapshot of a running VM is not possible (`validateSaveRestoreSupport` or the save failed).
    case snapshotUnsupported(String)
    /// The volume of the bundle has less free space than the operation needs (bytes).
    case insufficientSpace(needed: UInt64, available: UInt64)
    /// The VM runs in another process (another `nido`, or the app): only that process can act on it.
    case runningInAnotherProcess
    case invalidSnapshotName(String)
    case snapshotNameTaken(String)
    case snapshotNotFound(String)
    /// Virtualization.framework refused a saved state (`VMSession.restoreMachineState`): the
    /// caller discards it and starts the VM from cold.
    case restoreFailed(String)
    /// A snapshot restore failed and one of the VM's original files could not be put back: it is
    /// kept at this path (the next operation under the lock retries).
    case restoreIncomplete(String)
    /// The snapshot was created but the VM, paused for it, could not be resumed.
    case snapshotResumeFailed(snapshot: String, reason: String)
    /// A restore failed after its commit marker was written, and the marker could not be removed:
    /// the VM keeps the snapshot's files without a saved state to resume (the next start is cold).
    case restoreMarkerKept(String)
    /// An interrupted snapshot restore left files Nido could not put back or remove (paths): the
    /// VM is not started, nor snapshotted or restored, until someone looks at them.
    case restoreLeftovers([String])
    /// The VM could not be suspended (the reason); its state is not kept.
    case suspendFailed(String)
    /// The app runs from a disk image or a translocated path: a link to it would soon dangle.
    case commandTargetUnusable
    /// The `nido` command path is a link to another program (the path): never touched.
    case commandLinkForeign(String)
    /// The `nido` command path is a regular file and the user did not agree to replace it.
    case commandLinkIsFile(String)
    /// The `nido` command path is a directory or another special item (the path): never touched.
    case commandLinkNotAFile(String)
    /// Creating or removing the `nido` command link failed (the reason).
    case commandLinkFailed(String)
    /// The VM to clone is running (here or in another process): only a stopped VM is cloned.
    case cloneNeedsStoppedVM(String)
    /// The cloud-init seed (`seed.iso`, path) is not an ISO Nido can read, or lacks a file.
    case seedUnreadable(String)
    /// The VM is a template (name): it is not started nor cloned, only used by `create --from-template`.
    case isTemplate(String)
    /// The VM (name) is not a template.
    case notATemplate(String)
    /// `nido skill install` found a `SKILL.md` (path) that nido did not write; `--force` replaces it.
    case skillForeignFile(String)
    /// The `SKILL.md` (path) is a symbolic link: never followed, never replaced.
    case skillTargetIsLink(String)
    /// `NidoAgent.app` is not in this Nido build (or is not the signed helper Nido ships).
    case macAgentUnavailable
    /// Another running owner already serves the agent control socket (path): a VM whose id
    /// starts with the same 8 hex digits, or a copy of the same bundle. It is never taken over.
    case agentSocketInUse(String)
    /// The VM (name) has a suspended state: it cannot become a template until it is resumed and stopped.
    case templateHasSuspendedState(String)
    /// The key of the template (path, possibly empty) no longer exists and none was given.
    case templateKeyMissing(String)
    /// The guest account name for `nido ssh` does not match `^[a-z_][a-z0-9_-]{0,31}$`.
    case invalidSSHUser(String)
    /// The file (path) is not a macOS restore image Virtualization.framework can load.
    case notARestoreImage(String)
    /// Virtualization.framework cannot install this macOS version (e.g. "27.0") on this Mac.
    /// `requiredHostMajor` is set when the image's major version is newer than the host's: the
    /// user needs a Mac running at least that major version.
    case restoreImageUnsupported(version: String, requiredHostMajor: Int? = nil)
    /// A Linux session was asked without the serial console it needs (a programming error).
    case serialConsoleRequired
    /// `nido template save` (or the app) on a macOS VM: templates are Linux-only in M3b.
    case macTemplatesUnavailable
    /// Apple's limit of two running macOS VMs per Mac is reached: Virtualization refused to start
    /// or restore one more (`VZError.Code.virtualMachineLimitExceeded`), or a fresh Mac was asked
    /// while two already run.
    case macVMLimitReached
    /// The text is not a domain the controlled network can allow: an exact name or `*.suffix`,
    /// at least two labels, no IP literal (see `DomainPattern`).
    case invalidDomain(String)
    /// An `egress.json` that cannot be written as is (the reason, localized).
    case invalidEgressPolicy(String)
    /// gvproxy did not start (or is not the expected binary) for a controlled VM (the reason,
    /// localized): the VM has no network.
    case controlledNetworkUnavailable(String)
    /// vmnet did not start the private network's interface (the reason, localized): the VM starts
    /// without the private network (#12).
    case privateNetworkUnavailable(String)
    /// The private network is for Linux VMs (the VM's name).
    case privateNetworkNotForMac(String)
    /// Every address of the private network is taken.
    case privateNetworkFull
    /// The VM (name) is suspended: its machine can't gain or lose a network card.
    case privateNetworkSuspended(String)
    /// The host-only network is for Linux VMs (the VM's name, #24).
    case hostOnlyNotForMac(String)
    /// Every host-only subnet (`10.98.1.0` to `10.98.254.0`) is taken.
    case hostOnlyFull
    /// The VM (name) is suspended: its machine can't gain or lose its host-only card.
    case hostOnlySuspended(String)
    /// Sound is for Linux VMs (the VM's name, #25).
    case audioNotForMac(String)
    /// The VM (name) is suspended: its machine can't gain or lose its sound device.
    case audioSuspended(String)
    /// The VM (name) is suspended: its machine can't gain or lose the SPICE agent's port (#26).
    case spiceClipboardSuspended(String)
    /// A received bundle can't be imported (why, localized; #28).
    case importRefused(String)
    /// Converting a disk to ASIF is for macOS VMs (the VM's name, #27).
    case convertDiskNeedsMac(String)
    /// The macOS VM's disk (name) is ASIF already.
    case diskAlreadyASIF(String)
    /// The VM (name) is suspended: its saved state was taken with the raw disk.
    case convertDiskSuspended(String)
    /// A port forward of `config.json` Nido refuses (the reason, localized; see `PortForward.validate`).
    case invalidPortForward(String)
    /// The VM (name) has no installer ISO to detach.
    case noInstallerISO(String)
    /// The VM (name) is suspended: its installer ISO stays until it is resumed and shut down.
    case installerISOSuspended(String)
    /// USB passthrough (#14) needs macOS 27 on Apple silicon.
    case usbNeedsMacOS27
    /// USB passthrough is for Linux VMs (the VM's name).
    case usbNotForMac(String)
    /// The VM (name) is suspended: its machine can't gain or lose its USB controller.
    case usbSuspended(String)
    /// The VM (name) runs without a USB controller: turn USB devices on and restart it.
    case usbNoController(String)
    /// No USB device given to Nido matches (what the user typed).
    case usbDeviceNotFound(String)
    /// More than one USB device matches (what the user typed).
    case usbDeviceAmbiguous(String)
    /// The device (name) is attached to another VM (its name).
    case usbDeviceInUse(device: String, vm: String)
    /// The device (name) is attached to no VM.
    case usbDeviceNotAttached(String)
    /// Virtualization refused to attach or detach the device (the reason).
    case usbAttachFailed(String)
    /// The VM (name) isn't running in the Nido app, the only place a USB device can be attached.
    case usbNeedsApp(String)
    /// This copy of Nido can't receive USB devices (not signed with the USB entitlement).
    case usbUnavailableInBuild
    /// The Nido app isn't running (or doesn't answer): USB devices go only to VMs open in it.
    case usbAppNotRunning
    /// The encrypted disk's image couldn't be created, attached, filled or detached (the reason).
    case diskImageFailed(String)
    /// The VM (name) has an encrypted disk and its passphrase isn't in the Keychain.
    case diskKeyMissing(String)
    /// The VM (name) has a disk format this Nido doesn't know (the format): a newer Nido made it.
    case unknownDiskFormat(String, String)
    /// A new disk key was asked for a VM (name) whose disk isn't encrypted (#20).
    case noEncryptedDisk(String)
    /// The Mac's owner didn't confirm showing a disk passphrase (#21).
    case diskKeyAuthenticationFailed
    /// The entered passphrase doesn't open the VM's (name) disk (#21).
    case diskPassphraseRejected(String)
    /// A passphrase is already stored for the VM (name): an entered one never replaces it (#21).
    case diskKeyAlreadyStored(String)
    /// The VM's (name) disk is encrypted already (#22).
    case diskAlreadyEncrypted(String)
    /// A macOS VM (name): its disk is encrypted with FileVault in the guest (#22).
    case encryptDiskNeedsLinux(String)
    /// The VM (name) is suspended: its saved state was taken with the plain disk (#22).
    case encryptDiskSuspended(String)
    /// The VM (name) has snapshots (count) holding its plain disk (#22).
    case encryptDiskHasSnapshots(String, String)
    /// SSH to a controlled-network VM whose `gvproxy` is gone (`ssh-forward.json` names a PID that
    /// is dead or not a `gvproxy`): the VM has no network until it is restarted.
    case controlledNetworkInterrupted
    /// A base disk image Nido cannot turn into a raw disk (the reason, localized): a qcow2 with a
    /// backing file, encryption, an unsupported feature, or a damaged table.
    case unsupportedDiskImage(String)
}
