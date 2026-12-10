// SPDX-License-Identifier: Apache-2.0
import Foundation
import Virtualization

/// Size of the single virtio-gpu scanout of a VM with a window.
public struct DisplaySpec: Sendable, Equatable {
    public var widthInPixels: Int
    public var heightInPixels: Int

    public init(widthInPixels: Int, heightInPixels: Int) {
        self.widthInPixels = widthInPixels
        self.heightInPixels = heightInPixels
    }
}

/// A built configuration (Linux or macOS guest) and what the user should know about it (e.g. a
/// shared folder that is missing on the Mac and was left out).
public struct GuestConfiguration {
    public let configuration: VZVirtualMachineConfiguration
    /// Localized sentences, one per problem; empty when everything configured is there.
    public let warnings: [String]
    /// Names of the shared folders actually attached (those left out with a warning are not).
    public let attachedShareNames: [String]
    /// Whether the Rosetta device is actually attached.
    public let rosettaAttached: Bool
    /// Whether the installer ISO's USB drive is actually attached (`VMConfig.installerISOPath`).
    public let installerAttached: Bool
    /// Whether the machine has a screen (graphics device): every macOS VM, and a Linux VM made
    /// from an installer ISO (#16).
    public var hasDisplay: Bool { !configuration.graphicsDevices.isEmpty }
    /// The relay of a controlled network (`VMConfig.controlledNetwork`), already running; nil on
    /// Apple's NAT. Whoever keeps the configuration shuts it down when the machine is gone.
    public let egressRelay: EgressRelay?
    /// The private network's relay (`VMConfig.privateNetwork`, #12), already running; nil for a VM
    /// not on it. Whoever keeps the configuration shuts it down when the machine is gone.
    public let privateRelay: PrivateNetworkRelay?
    /// The host-only network's relay (`VMConfig.hostOnly`, #24), already running; nil without one.
    public let hostOnlyRelay: PrivateNetworkRelay?
    /// The encrypted disk attached for this configuration (#17), detached once the machine is
    /// gone (`VMSession`) or will never run (`shutdownRelays`).
    public let encryptedDisk: AttachedEncryptedDisk?

    public init(
        configuration: VZVirtualMachineConfiguration, warnings: [String],
        attachedShareNames: [String] = [], rosettaAttached: Bool = false, egressRelay: EgressRelay? = nil,
        installerAttached: Bool = false, privateRelay: PrivateNetworkRelay? = nil,
        hostOnlyRelay: PrivateNetworkRelay? = nil, encryptedDisk: AttachedEncryptedDisk? = nil
    ) {
        self.configuration = configuration
        self.warnings = warnings
        self.attachedShareNames = attachedShareNames
        self.rosettaAttached = rosettaAttached
        self.egressRelay = egressRelay
        self.installerAttached = installerAttached
        self.privateRelay = privateRelay
        self.hostOnlyRelay = hostOnlyRelay
        self.encryptedDisk = encryptedDisk
    }

    /// Shuts down the relays this configuration started and detaches its encrypted disk (the
    /// machine will never run).
    public func shutdownRelays() {
        egressRelay?.shutdown()
        privateRelay?.shutdown()
        hostOnlyRelay?.shutdown()
        encryptedDisk?.detach()
    }

    /// `VMConfig.effectiveStateHash` of `config` with the devices this configuration attaches:
    /// the hash a state saved from a machine built from it is stored with.
    public func stateHash(for config: VMConfig) -> String {
        config.effectiveStateHash(
            attachedShareNames: attachedShareNames, rosettaAttached: rosettaAttached,
            installerAttached: installerAttached)
    }
}

/// Builds a minimal-surface `VZVirtualMachineConfiguration` for a Linux guest:
/// EFI boot, virtio disk + read-only seed, network, entropy, balloon, serial console.
/// The network is Apple's NAT, or with `VMConfig.controlledNetwork` Nido's relay
/// (`EgressRelay`, started here with `egress`); never NAT for a controlled VM: when gvproxy does
/// not start, the relay's attachment leads nowhere and a warning says the VM has no network.
/// Graphics and input (USB keyboard, absolute pointer) when a `DisplaySpec` is given, and always
/// for a VM made from an installer ISO (`installerDisplay`, #16): installers and the systems they
/// install write to `tty0`, not to the virtio console, so the screen is their only console.
/// One VirtioFS device (tag `nido`) sharing the config's folders that still pass
/// `SharedFolder.validate`; the others are left out and reported in `warnings`.
/// A second VirtioFS device (tag `rosetta`) only when the config turns Rosetta on and this Mac
/// has it installed (`rosettaState`, injectable for tests); otherwise a warning says why.
/// A virtio-socket device and the `nido` directory-sharing device (empty unless folders are
/// shared) are always attached; otherwise no graphics, input, audio or USB.
public enum LinuxConfigurationBuilder {
    /// The screen of a VM made from an installer ISO when the caller gives none (the CLI: headless,
    /// but the same machine as in the app, so a state saved in one resumes in the other).
    public static let installerDisplay = DisplaySpec(widthInPixels: 1280, heightInPixels: 800)

    /// Both overloads refuse bundles whose inner files are symlinks, hard links or owned by
    /// someone else (`VMBundle.verifyInnerFiles(for: .linux)`) before referencing any of them.
    ///
    /// The CLI's console: the guest writes to `console` (console.log), nothing is read from the host.
    public static func make(
        bundle: VMBundle, config: VMConfig, console: FileHandle,
        display: DisplaySpec? = nil, imageCache: URL = ImageStore.defaultCacheRoot(),
        rosettaState: RosettaState = .current, egress: EgressRelay.Options = .init(),
        privateNetwork: PrivateNetworkRelay.Options = .init(), hostOnly: PrivateNetworkRelay.Options? = nil,
        disks: EncryptedDiskSource = .system
    ) throws -> GuestConfiguration {
        try make(bundle: bundle, config: config, display: display, imageCache: imageCache,
                 rosettaState: rosettaState, egress: egress, privateNetwork: privateNetwork, hostOnly: hostOnly, disks: disks,
                 serial: VZFileHandleSerialPortAttachment(fileHandleForReading: nil, fileHandleForWriting: console))
    }

    /// The app's interactive console: the guest reads `serialConsole`'s input pipe and writes to
    /// its output pipe (tee'd into console.log by `SerialConsole`). Otherwise the same configuration.
    /// `relay`: the controlled network's relay, already started by the caller (the app starts it
    /// off the main actor: gvproxy may take seconds); nil starts one here with `egress`.
    public static func make(
        bundle: VMBundle, config: VMConfig, serialConsole: SerialConsole,
        display: DisplaySpec? = nil, imageCache: URL = ImageStore.defaultCacheRoot(),
        rosettaState: RosettaState = .current, egress: EgressRelay.Options = .init(), relay: EgressRelay? = nil,
        privateNetwork: PrivateNetworkRelay.Options = .init(), hostOnly: PrivateNetworkRelay.Options? = nil,
        disks: EncryptedDiskSource = .system
    ) throws -> GuestConfiguration {
        try make(bundle: bundle, config: config, display: display, imageCache: imageCache,
                 rosettaState: rosettaState, egress: egress, relay: relay, privateNetwork: privateNetwork,
                 hostOnly: hostOnly, disks: disks,
                 serial: VZFileHandleSerialPortAttachment(
                    fileHandleForReading: serialConsole.guestReadHandle,
                    fileHandleForWriting: serialConsole.guestWriteHandle))
    }

    /// An encrypted disk (#17) is attached first, after the inner files are checked, and detached
    /// again when anything after it fails.
    private static func make(
        bundle: VMBundle, config: VMConfig, display: DisplaySpec?, imageCache: URL,
        rosettaState: RosettaState, egress: EgressRelay.Options, relay started: EgressRelay? = nil,
        privateNetwork: PrivateNetworkRelay.Options, hostOnly: PrivateNetworkRelay.Options?,
        disks: EncryptedDiskSource, serial attachment: VZSerialPortAttachment
    ) throws -> GuestConfiguration {
        try bundle.verifyInnerFiles(for: .linux)
        let encryptedDisk = config.hasEncryptedDisk ? try disks.attach(bundle: bundle, config: config) : nil
        do {
            return try build(
                bundle: bundle, config: config, display: display, imageCache: imageCache,
                rosettaState: rosettaState, egress: egress, relay: started, privateNetwork: privateNetwork,
                hostOnly: hostOnly, serial: attachment, encryptedDisk: encryptedDisk)
        } catch {
            encryptedDisk?.detach()
            throw error
        }
    }

    private static func build(
        bundle: VMBundle, config: VMConfig, display: DisplaySpec?, imageCache: URL,
        rosettaState: RosettaState, egress: EgressRelay.Options, relay started: EgressRelay?,
        privateNetwork: PrivateNetworkRelay.Options, hostOnly: PrivateNetworkRelay.Options?,
        serial attachment: VZSerialPortAttachment, encryptedDisk: AttachedEncryptedDisk?
    ) throws -> GuestConfiguration {
        guard let mac = VZMACAddress(string: config.macAddress) else {
            throw NidoError.invalidResources(L10n.string("invalid MAC address"))
        }
        let identifierData = try Data(contentsOf: bundle.machineIdentifierURL)
        guard let identifier = VZGenericMachineIdentifier(dataRepresentation: identifierData) else {
            throw NidoError.invalidResources(L10n.string("invalid machine identifier"))
        }

        let configuration = VZVirtualMachineConfiguration()
        configuration.cpuCount = config.cpuCount
        configuration.memorySize = config.memoryBytes

        let bootLoader = VZEFIBootLoader()
        bootLoader.variableStore = VZEFIVariableStore(url: bundle.nvramURL)
        configuration.bootLoader = bootLoader

        let platform = VZGenericPlatformConfiguration()
        platform.machineIdentifier = identifier
        configuration.platform = platform

        // Main disk: host-cached reads/writes, every guest flush still a full sync (`F_FULLFSYNC`).
        // Measurements and decision: docs/DISK-CACHING.md. The seed is read-only and tiny, so the
        // default attachment is enough. A VM made from an installer ISO has no seed.
        // An encrypted disk is the device Nido attached (#17), every guest flush a full sync too.
        let disk: VZStorageDeviceAttachment = if let encryptedDisk {
            try VZDiskBlockDeviceStorageDeviceAttachment(
                fileHandle: encryptedDisk.handle, readOnly: false, synchronizationMode: .full)
        } else {
            try VZDiskImageStorageDeviceAttachment(
                url: bundle.diskURL, readOnly: false, cachingMode: .cached, synchronizationMode: .full)
        }
        var storage: [VZStorageDeviceConfiguration] = [VZVirtioBlockDeviceConfiguration(attachment: disk)]
        if bundle.hasSeed {
            let seed = try VZDiskImageStorageDeviceAttachment(url: bundle.seedURL, readOnly: true)
            storage.append(VZVirtioBlockDeviceConfiguration(attachment: seed))
        }
        // The installer ISO, read-only, after the disk: once the system is installed, the
        // firmware boots it from the disk. An ISO gone from the Mac is left out with a warning.
        var installerWarnings: [String] = []
        var installerAttached = false
        if let iso = config.installerISOPath {
            if InstallerMedia.isRegularFile(iso) {
                let attachment = try VZDiskImageStorageDeviceAttachment(url: URL(fileURLWithPath: iso), readOnly: true)
                storage.append(VZUSBMassStorageDeviceConfiguration(attachment: attachment))
                installerAttached = true
            } else {
                installerWarnings.append(ConsoleSanitizer.escapingControls(L10n.string(
                    "Installer ISO not found on the Mac (\(iso)): the VM starts without it.")))
            }
        }
        configuration.storageDevices = storage

        let network = try networkDevice(bundle: bundle, config: config, mac: mac, egress: egress, started: started)
        var warnings = installerWarnings + network.warnings
        let egressRelay = network.relay
        configuration.networkDevices = [network.device]
        var privateRelay: PrivateNetworkRelay?
        if let member = config.privateNetwork {
            do {
                let card = try privateCard(bundle: bundle, member: member, options: privateNetwork)
                configuration.networkDevices.append(card.device)
                privateRelay = card.relay
                if let failure = card.relay.startFailure {
                    warnings.append(ConsoleSanitizer.escapingControls(
                        L10n.string("Private network not started (\(failure)): the VM starts without it.")))
                }
            } catch {
                egressRelay?.shutdown()
                throw error
            }
        }
        var hostOnlyRelay: PrivateNetworkRelay?
        if let link = config.hostOnly {
            do {
                guard let cardMAC = VZMACAddress(string: link.macAddress) else {
                    throw NidoError.invalidResources(L10n.string("invalid MAC address"))
                }
                let relay = try PrivateNetworkRelay(
                    network: link.network, macAddress: link.macAddress, onlyPeer: link.macSideAddress,
                    options: hostOnly ?? .hostOnly(link))
                let card = VZVirtioNetworkDeviceConfiguration()
                card.macAddress = cardMAC
                card.attachment = VZFileHandleNetworkDeviceAttachment(fileHandle: relay.guestHandle)
                configuration.networkDevices.append(card)
                hostOnlyRelay = relay
                if let failure = relay.startFailure {
                    warnings.append(ConsoleSanitizer.escapingControls(
                        L10n.string("Host-only network not started (\(failure)): the VM starts without it.")))
                }
            } catch {
                egressRelay?.shutdown()
                privateRelay?.shutdown()
                throw error
            }
        }

        configuration.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
        // Sound only when asked (#25); the microphone's input stream only with it.
        configuration.audioDevices = GuestAudio.devices(for: config.audio)
        // An empty USB controller for `VMConfig.usbPassthrough` (#14): a device of the Mac is
        // attached to it later, while the VM runs, and only by the app (`USBPassthroughHub`).
        if config.usbPassthrough, USBPassthrough.isHostSupported {
            configuration.usbControllers = [VZXHCIControllerConfiguration()]
        }
        configuration.memoryBalloonDevices = [VZVirtioTraditionalMemoryBalloonDeviceConfiguration()]

        let serial = VZVirtioConsoleDeviceSerialPortConfiguration()
        serial.attachment = attachment
        configuration.serialPorts = [serial]

        if let display = display ?? (config.isFromInstallerISO ? installerDisplay : nil) {
            let graphics = VZVirtioGraphicsDeviceConfiguration()
            graphics.scanouts = [
                VZVirtioGraphicsScanoutConfiguration(
                    widthInPixels: display.widthInPixels, heightInPixels: display.heightInPixels)
            ]
            configuration.graphicsDevices = [graphics]
            configuration.keyboards = [VZUSBKeyboardConfiguration()]
            configuration.pointingDevices = [VZUSBScreenCoordinatePointingDeviceConfiguration()]
            // The clipboard, only when asked (#26): one console device, its only port the SPICE
            // agent's. Nothing without a screen: there is no desktop to share with.
            if config.spiceClipboard {
                let agent = VZSpiceAgentPortAttachment()
                agent.sharesClipboard = true
                let port = VZVirtioConsolePortConfiguration()
                port.name = VZSpiceAgentPortAttachment.spiceAgentPortName
                port.attachment = agent
                let console = VZVirtioConsoleDeviceConfiguration()
                console.ports[0] = port
                configuration.consoleDevices = [console]
            }
        }

        var attachedShareNames: [String] = []
        var rosettaAttached = false
        var directorySharing: [VZDirectorySharingDeviceConfiguration] = []
        // The `nido` device is always attached, even with nothing to share (an empty share), so a
        // folder can be added to the running VM later by replacing its `share`.
        let shared = sharedDirectories(
            config.sharedFolders, paths: NidoPaths(root: bundle.url.deletingLastPathComponent()),
            imageCache: imageCache)
        warnings += shared.warnings
        let nido = VZVirtioFileSystemDeviceConfiguration(tag: SharedFolder.tag)
        nido.share = VZMultipleDirectoryShare(directories: shared.directories)
        directorySharing.append(nido)
        attachedShareNames = shared.directories.keys.sorted()
        if config.rosetta {
            let rosetta = RosettaSupport.device(state: rosettaState)
            if let device = rosetta.device {
                directorySharing.append(device)
                rosettaAttached = true
            }
            if let warning = rosetta.warning { warnings.append(warning) }
        }
        configuration.directorySharingDevices = directorySharing
        // virtio-socket for the Guest Tools monitor (and later the AI bridge); nothing is
        // listening on the Mac side unless the session registers a listener.
        configuration.socketDevices = [VZVirtioSocketDeviceConfiguration()]

        return GuestConfiguration(
            configuration: configuration, warnings: warnings,
            attachedShareNames: attachedShareNames, rosettaAttached: rosettaAttached, egressRelay: egressRelay,
            installerAttached: installerAttached, privateRelay: privateRelay, hostOnlyRelay: hostOnlyRelay,
            encryptedDisk: encryptedDisk)
    }

    /// The second network card of a VM on the private network (#12): `member`'s MAC on a relay to
    /// the root's network (`PrivateNetwork.identifier`). An identifier that can't be read or made
    /// is a start failure of that relay (the card leads nowhere), never a failed start.
    static func privateCard(
        bundle: VMBundle, member: PrivateNetworkMember, options: PrivateNetworkRelay.Options
    ) throws -> (device: VZVirtioNetworkDeviceConfiguration, relay: PrivateNetworkRelay) {
        guard let mac = VZMACAddress(string: member.macAddress) else {
            throw NidoError.invalidResources(L10n.string("invalid MAC address"))
        }
        let card = VZVirtioNetworkDeviceConfiguration()
        card.macAddress = mac
        let network: UUID
        var start = options
        do {
            network = try PrivateNetwork.identifier(paths: NidoPaths(root: bundle.url.deletingLastPathComponent()))
        } catch {
            let reason = error.localizedDescription
            network = UUID()
            start = PrivateNetworkRelay.Options { _, _ in throw NidoError.privateNetworkUnavailable(reason) }
        }
        let relay = try PrivateNetworkRelay(network: network, member: member, options: start)
        card.attachment = VZFileHandleNetworkDeviceAttachment(fileHandle: relay.guestHandle)
        return (card, relay)
    }

    /// The network device of a guest (Linux or macOS) with the config's MAC address: Apple's NAT,
    /// or with `VMConfig.controlledNetwork` the relay's attachment (`started`, or a relay started
    /// here with `egress`). Never NAT for a controlled VM: when gvproxy does not start, the
    /// attachment leads nowhere and the warning says the VM has no network; a log the relay cannot
    /// open is a warning too (`EgressRelay.logUnavailableWarning`). Call it after every
    /// other check that can throw, so a relay started here is never left behind.
    static func networkDevice(
        bundle: VMBundle, config: VMConfig, mac: VZMACAddress, egress: EgressRelay.Options, started: EgressRelay?
    ) throws -> (device: VZVirtioNetworkDeviceConfiguration, relay: EgressRelay?, warnings: [String]) {
        let network = VZVirtioNetworkDeviceConfiguration()
        network.macAddress = mac
        guard config.controlledNetwork == true else {
            // A relay started for a config that turned out not to be controlled leads nowhere.
            started?.shutdown()
            network.attachment = VZNATNetworkDeviceAttachment()
            return (network, nil, [])
        }
        let relay = try started ?? EgressRelay(bundle: bundle, guestMAC: config.macAddress, options: egress)
        network.attachment = VZFileHandleNetworkDeviceAttachment(fileHandle: relay.guestHandle)
        var warnings: [String] = []
        if let failure = relay.startFailure {
            warnings.append(ConsoleSanitizer.escapingControls(
                L10n.string("Controlled network not started (\(failure)): the VM starts without a network.")))
        }
        if relay.logFailure != nil { warnings.append(EgressRelay.logUnavailableWarning) }
        return (network, relay, warnings)
    }

    /// The shared folders that may be shared right now: each is validated again (it may have been
    /// moved, removed or replaced by a symlink since it was added). A folder that fails, has an
    /// invalid name or repeats a name is left out with a warning, never failing the start.
    /// So is one whose path now resolves somewhere else than the path saved when it was added
    /// (ruling R-M3A-23): a folder swapped for a symlink, even to a place that could be shared,
    /// is never followed silently.
    static func sharedDirectories(
        _ folders: [SharedFolder], paths: NidoPaths, imageCache: URL
    ) -> (directories: [String: VZSharedDirectory], warnings: [String]) {
        var directories: [String: VZSharedDirectory] = [:]
        var seen = Set<String>()
        var warnings: [String] = []
        for folder in folders {
            do {
                try SharedFolder.validateName(folder.name)
                guard seen.insert(folder.name.lowercased()).inserted else {
                    throw NidoError.shareNameTaken(folder.name)
                }
                let url = try SharedFolder.validate(hostPath: folder.hostPath, paths: paths, imageCache: imageCache)
                guard comparablePath(url.path) == comparablePath(folder.hostPath) else {
                    throw NidoError.sharedFolderRefused(L10n.string(
                        "\(folder.hostPath) now leads to \(url.path), not to the folder that was added; if that’s the right one, remove it and add it again"))
                }
                directories[folder.name] = VZSharedDirectory(url: url, readOnly: folder.readOnly)
            } catch {
                warnings.append(warning(for: folder, error: error))
            }
        }
        return (directories, warnings)
    }

    /// A path as compared with the one saved: case-insensitive, without a trailing slash, and with
    /// the data volume's firmlink prefix (`/System/Volumes/Data`) dropped, as `validate` does.
    static func comparablePath(_ path: String) -> String {
        var lower = path.lowercased()
        while lower.count > 1, lower.hasSuffix("/") { lower.removeLast() }
        let data = "/system/volumes/data"
        if lower.hasPrefix(data + "/") { lower = String(lower.dropFirst(data.count)) }
        return lower
    }

    /// The warning (localized) for a folder left out; control characters of a hand-edited
    /// `config.json` are escaped (it is printed in the terminal).
    private static func warning(for folder: SharedFolder, error: any Error) -> String {
        let text: String
        if case NidoError.sharedFolderMissing = error {
            text = L10n.string("Shared folder \(folder.name) not found on the Mac (\(folder.hostPath)): the VM starts without it.")
        } else {
            let reason = (error as? NidoError)?.errorDescription ?? error.localizedDescription
            text = L10n.string("Shared folder \(folder.name) left out (\(reason)): the VM starts without it.")
        }
        return ConsoleSanitizer.escapingControls(text)
    }
}
