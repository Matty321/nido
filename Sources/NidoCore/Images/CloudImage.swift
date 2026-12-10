// SPDX-License-Identifier: Apache-2.0
import Foundation

/// The Linux distributions of Nido's catalog. Recorded in `VMConfig.distribution` (nil there
/// means Debian 13: every Linux VM created before Ubuntu was in the catalog). Fedora has an
/// arm64 image only.
public enum LinuxDistribution: String, Codable, Sendable, CaseIterable {
    /// Debian's cloud kernel has no sound or USB: this puts the generic one in its place. Both
    /// steps are needed: with the same version installed, GRUB boots the cloud kernel first.
    public static let debianGenericKernelCommand = "sudo apt install linux-image-arm64 && sudo apt purge 'linux-image-*cloud*'"

    case debian13 = "debian-13"
    case ubuntu2604 = "ubuntu-26.04"
    case ubuntu2404 = "ubuntu-24.04"
    case fedora45 = "fedora-45"

    /// "Debian 13", "Ubuntu 26.04 LTS": the library card, `nido list` and the wizard.
    public var displayName: String {
        switch self {
        case .debian13: "Debian 13"
        case .ubuntu2604: "Ubuntu 26.04 LTS"
        case .ubuntu2404: "Ubuntu 24.04 LTS"
        case .fedora45: "Fedora 45"
        }
    }

    public var isUbuntu: Bool { self == .ubuntu2604 || self == .ubuntu2404 }
    public var isFedora: Bool { self == .fedora45 }

    /// The guest's NTP client, which the seed pins to `GuestTimeSync.server`.
    public var timeClient: GuestTimeSync.Client {
        switch self {
        case .ubuntu2604: .chrony
        case .fedora45: .chronyd
        case .debian13, .ubuntu2404: .timesyncd
        }
    }

    /// The catalog image of this distribution for this Mac's architecture; nil if it has none.
    public var image: CloudImage? { image(for: HostPlatform.current.architecture) }

    /// The catalog image of this distribution for `architecture`; nil for Fedora on Intel.
    public func image(for architecture: CPUArchitecture) -> CloudImage? {
        switch (self, architecture) {
        case (.debian13, .arm64): CloudImageCatalog.debian13
        case (.ubuntu2604, .arm64): CloudImageCatalog.ubuntu2604
        case (.ubuntu2404, .arm64): CloudImageCatalog.ubuntu2404
        case (.fedora45, .arm64): CloudImageCatalog.fedora45
        case (.debian13, .x86_64): CloudImageCatalog.debian13Amd64
        case (.ubuntu2604, .x86_64): CloudImageCatalog.ubuntu2604Amd64
        case (.ubuntu2404, .x86_64): CloudImageCatalog.ubuntu2404Amd64
        case (.fedora45, .x86_64): nil
        }
    }
}

/// How the checksum list of an image is written and hashed.
public enum ChecksumAlgorithm: String, Sendable, Equatable {
    /// `SHA512SUMS` (Debian).
    case sha512
    /// `SHA256SUMS` (Ubuntu).
    case sha256

    /// Length of a digest in lowercase hex.
    public var hexLength: Int { self == .sha512 ? 128 : 64 }
}

/// How the lines of a checksum list are written (`Checksums.parse`).
public enum ChecksumFormat: Sendable, Equatable {
    /// `digest  name` or `digest *name`: Debian's `SHA512SUMS`, Ubuntu's `SHA256SUMS`.
    case sums
    /// `SHA256 (name) = digest`: Fedora's `CHECKSUM`.
    case bsd
}

/// A downloadable cloud image together with the URL of its checksum list.
public struct CloudImage: Sendable, Equatable {
    public let id: String
    public let fileName: String
    public let url: URL
    public let checksumsURL: URL
    /// Largest accepted download: a larger declared `Content-Length` is refused before
    /// writing, and the transfer is aborted as soon as more bytes than this arrive.
    public let maxBytes: UInt64
    /// The hash `checksumsURL` lists (and the cache sidecar stores).
    public let checksum: ChecksumAlgorithm
    /// How `checksumsURL` writes its lines.
    public let checksumFormat: ChecksumFormat
    public let distribution: LinuxDistribution
    /// The OpenPGP signature of `checksumsURL` and the built-in keys it must verify with, any of
    /// them (`OpenPGPSignature`): Ubuntu signs its lists in a separate file, Fedora in the list
    /// itself; Debian's cloud images publish none.
    public let signature: Signature?
    /// Debian's build manifest (`DebianBuildManifest`), next to the image and listed in
    /// `checksumsURL`: checked against the list and the image's digest, and against an older
    /// build served again. Nil for Ubuntu (its signed list has its own protection).
    public let manifest: Manifest?

    public struct Manifest: Sendable, Equatable {
        public let url: URL
        /// The `upload.cloud.debian.org/image-format` of `fileName` ("raw").
        public let imageFormat: String
        public init(url: URL, imageFormat: String) { self.url = url; self.imageFormat = imageFormat }
        /// The manifest's name in the checksum list.
        public var fileName: String { url.lastPathComponent }
    }

    public struct Signature: Sendable, Equatable {
        /// The detached signature (Ubuntu's `SHA256SUMS.gpg`); nil when the list is signed in
        /// place (`-----BEGIN PGP SIGNED MESSAGE-----`, Fedora's `CHECKSUM`).
        public let url: URL?
        public let keys: [OpenPGPPublicKey]
        public init(url: URL, keys: [OpenPGPPublicKey]) { self.url = url; self.keys = keys }
        private init(keys: [OpenPGPPublicKey]) { url = nil; self.keys = keys }
        /// A list signed in place, by any of `keys`.
        public static func inPlace(keys: [OpenPGPPublicKey]) -> Signature { Signature(keys: keys) }
    }

    public init(
        id: String, fileName: String, url: URL, checksumsURL: URL, maxBytes: UInt64,
        checksum: ChecksumAlgorithm = .sha512, checksumFormat: ChecksumFormat = .sums,
        distribution: LinuxDistribution = .debian13, signature: Signature? = nil, manifest: Manifest? = nil
    ) {
        self.id = id
        self.fileName = fileName
        self.url = url
        self.checksumsURL = checksumsURL
        self.maxBytes = maxBytes
        self.checksum = checksum
        self.checksumFormat = checksumFormat
        self.distribution = distribution
        self.signature = signature
        self.manifest = manifest
    }

    /// Cache sidecar holding the verified digest: `<fileName>.sha512` or `<fileName>.sha256`.
    public var sidecarName: String { fileName + "." + checksum.rawValue }
}

/// Built-in catalog of supported cloud images. Debian publishes a raw disk; Ubuntu and Fedora
/// only a qcow2, which `VMFactory` turns into the VM's raw disk with `Qcow2Image`.
public enum CloudImageCatalog {
    public static let debian13 = CloudImage(
        id: "debian-13",
        fileName: "debian-13-genericcloud-arm64.raw",
        url: URL(string: "https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-arm64.raw")!,
        checksumsURL: URL(string: "https://cloud.debian.org/images/cloud/trixie/latest/SHA512SUMS")!,
        maxBytes: 8 << 30,
        manifest: .init(
            url: URL(string: "https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-arm64.json")!,
            imageFormat: "raw")
    )

    /// Ubuntu Server 26.04 LTS (Resolute Raccoon), the latest release of its cloud image.
    public static let ubuntu2604 = CloudImage(
        id: "ubuntu-26.04",
        fileName: "ubuntu-26.04-server-cloudimg-arm64.img",
        url: URL(string: "https://cloud-images.ubuntu.com/releases/resolute/release/ubuntu-26.04-server-cloudimg-arm64.img")!,
        checksumsURL: URL(string: "https://cloud-images.ubuntu.com/releases/resolute/release/SHA256SUMS")!,
        maxBytes: 4 << 30, checksum: .sha256, distribution: .ubuntu2604,
        signature: .init(
            url: URL(string: "https://cloud-images.ubuntu.com/releases/resolute/release/SHA256SUMS.gpg")!,
            keys: UbuntuCloudImageKey.keys)
    )

    /// Ubuntu Server 24.04 LTS (Noble Numbat), the latest release of its cloud image.
    public static let ubuntu2404 = CloudImage(
        id: "ubuntu-24.04",
        fileName: "ubuntu-24.04-server-cloudimg-arm64.img",
        url: URL(string: "https://cloud-images.ubuntu.com/releases/noble/release/ubuntu-24.04-server-cloudimg-arm64.img")!,
        checksumsURL: URL(string: "https://cloud-images.ubuntu.com/releases/noble/release/SHA256SUMS")!,
        maxBytes: 4 << 30, checksum: .sha256, distribution: .ubuntu2404,
        signature: .init(
            url: URL(string: "https://cloud-images.ubuntu.com/releases/noble/release/SHA256SUMS.gpg")!,
            keys: UbuntuCloudImageKey.keys)
    )

    /// Fedora Cloud 45 (Generic, qcow2), arm64 only, from Fedora's own server. Its `CHECKSUM`
    /// lists SHA-256 digests in BSD format and is signed in place with Fedora 45's key. A
    /// release's files never change after it is published: the compose (1.4) is fixed.
    public static let fedora45 = CloudImage(
        id: "fedora-45",
        fileName: "Fedora-Cloud-Base-Generic-45-1.4.aarch64.qcow2",
        url: URL(string: "https://dl.fedoraproject.org/pub/fedora/linux/releases/45/Cloud/aarch64/images/Fedora-Cloud-Base-Generic-45-1.4.aarch64.qcow2")!,
        checksumsURL: URL(string: "https://dl.fedoraproject.org/pub/fedora/linux/releases/45/Cloud/aarch64/images/Fedora-Cloud-45-1.4-aarch64-CHECKSUM")!,
        maxBytes: 4 << 30, checksum: .sha256, checksumFormat: .bsd, distribution: .fedora45,
        signature: .inPlace(keys: FedoraCloudImageKey.keys)
    )

    /// The amd64 images (Intel Macs): the arm64 URLs with `arm64` replaced by `amd64`, the same
    /// checksum lists and the same verification.
    public static let debian13Amd64 = CloudImage(
        id: "debian-13",
        fileName: "debian-13-genericcloud-amd64.raw",
        url: URL(string: "https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.raw")!,
        checksumsURL: debian13.checksumsURL,
        maxBytes: debian13.maxBytes,
        manifest: .init(
            url: URL(string: "https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.json")!,
            imageFormat: "raw")
    )

    public static let ubuntu2604Amd64 = CloudImage(
        id: "ubuntu-26.04",
        fileName: "ubuntu-26.04-server-cloudimg-amd64.img",
        url: URL(string: "https://cloud-images.ubuntu.com/releases/resolute/release/ubuntu-26.04-server-cloudimg-amd64.img")!,
        checksumsURL: ubuntu2604.checksumsURL,
        maxBytes: ubuntu2604.maxBytes, checksum: .sha256, distribution: .ubuntu2604,
        signature: ubuntu2604.signature
    )

    public static let ubuntu2404Amd64 = CloudImage(
        id: "ubuntu-24.04",
        fileName: "ubuntu-24.04-server-cloudimg-amd64.img",
        url: URL(string: "https://cloud-images.ubuntu.com/releases/noble/release/ubuntu-24.04-server-cloudimg-amd64.img")!,
        checksumsURL: ubuntu2404.checksumsURL,
        maxBytes: ubuntu2404.maxBytes, checksum: .sha256, distribution: .ubuntu2404,
        signature: ubuntu2404.signature
    )

    /// Every arm64 catalog image, in the order the wizard and `nido create` show them.
    public static let all = [debian13, ubuntu2604, ubuntu2404, fedora45]

    /// Every catalog image of `architecture`, in the same order.
    public static func all(for architecture: CPUArchitecture) -> [CloudImage] {
        LinuxDistribution.allCases.compactMap { $0.image(for: architecture) }
    }

    /// The image with id `id` for `architecture` (this Mac's by default).
    public static func image(id: String, architecture: CPUArchitecture = HostPlatform.current.architecture) -> CloudImage? {
        all(for: architecture).first { $0.id == id }
    }
}

/// What a catalog guest's kernel needs for USB devices (#34), checked on 2026-12-10 on cloud
/// images with a USB controller: every one has the XHCI driver and `usb-storage`.
/// - Debian 13: the cloud kernel has no USB at all (`debianGenericKernelCommand`).
/// - Ubuntu 26.04: everything, in `linux-modules`.
/// - Ubuntu 24.04: storage and keyboards; serial adapters (`cdc_acm`, `ftdi_sio`) and USB sound are
///   in `linux-modules-extra`.
/// - Fedora 45: storage, keyboards and `cdc_acm`; `ftdi_sio` and USB sound are in `kernel-modules`.
public struct USBKernelHint: Equatable, Sendable {
    /// Localized: what the kernel lacks, ending with a colon before `command`.
    public let text: String
    /// What to run once in the guest.
    public let command: String

    /// The hint for a guest of `distribution`; nil when its kernel needs nothing, or for a VM made
    /// from an installer ISO (nil distribution: whatever kernel the user installed).
    public static func forGuest(_ distribution: LinuxDistribution?) -> USBKernelHint? {
        switch distribution {
        case .debian13:
            USBKernelHint(
                text: L10n.string("The VM’s kernel needs USB support: Debian’s cloud kernel has none. In a Debian VM, run this once, then restart it:"),
                command: LinuxDistribution.debianGenericKernelCommand)
        case .ubuntu2404:
            USBKernelHint(
                text: L10n.string("Ubuntu 24.04’s kernel has USB storage and keyboards; serial adapters and USB sound also need this package. Run this once:"),
                command: "sudo apt install linux-modules-extra-$(uname -r)")
        case .fedora45:
            USBKernelHint(
                text: L10n.string("Fedora 45’s kernel has USB storage, keyboards and CDC ACM serial devices; other serial adapters and USB sound also need this package. Run this once:"),
                command: "sudo dnf install kernel-modules")
        case .ubuntu2604, nil:
            nil
        }
    }
}
