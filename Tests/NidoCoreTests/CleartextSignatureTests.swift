// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import NidoCore

/// Checksum lists signed in place (RFC 4880 §7, "-----BEGIN PGP SIGNED MESSAGE-----"): Fedora's
/// `CHECKSUM`. Only the signed text comes back; anything around it, or a changed line, is refused.
@Suite(.italian) struct CleartextSignatureTests {
    /// Fedora 45 Cloud aarch64 `CHECKSUM`, as published on dl.fedoraproject.org (December 2026).
    static let fedora = """
        -----BEGIN PGP SIGNED MESSAGE-----
        Hash: SHA256
        
        # Fedora-Cloud-Base-AmazonEC2-45-1.4.aarch64.raw.xz: 567490936 bytes
        SHA256 (Fedora-Cloud-Base-AmazonEC2-45-1.4.aarch64.raw.xz) = 37876d647caa2a1bb28e592a6ec576e021433fc70acc21f8e18454e4f3c88187
        # Fedora-Cloud-Base-Azure-45-1.4.aarch64.vhdfixed.xz: 598521216 bytes
        SHA256 (Fedora-Cloud-Base-Azure-45-1.4.aarch64.vhdfixed.xz) = db94728b1c4fc770e3cf2303dbbc2e00f5e9ba4d2adde44d7942dc0a5cea20fe
        # Fedora-Cloud-Base-GCE-45-1.4.aarch64.tar.gz: 583456984 bytes
        SHA256 (Fedora-Cloud-Base-GCE-45-1.4.aarch64.tar.gz) = 24fa97c7d23b7b160f4b1b1cc26aab588de5d924aee416ec48b93b8b2d092623
        # Fedora-Cloud-Base-Generic-45-1.4.aarch64.qcow2: 596705280 bytes
        SHA256 (Fedora-Cloud-Base-Generic-45-1.4.aarch64.qcow2) = 1632acc8bc14d45b6c9596a0acc71b070d3748d1abdcf1a519be5c983bb0286c
        # Fedora-Cloud-Base-UEFI-UKI-45-1.4.aarch64.qcow2: 623050752 bytes
        SHA256 (Fedora-Cloud-Base-UEFI-UKI-45-1.4.aarch64.qcow2) = f51f556104434e66df591d647d3e54254cc722378c5ac31c4b1c37b15075e4f1
        # Fedora-Cloud-Base-Vagrant-libvirt-45-1.4.aarch64.vagrant.libvirt.box: 787600356 bytes
        SHA256 (Fedora-Cloud-Base-Vagrant-libvirt-45-1.4.aarch64.vagrant.libvirt.box) = afedd0b6ed8579457deb2808942590c716d05c3780c12141a0b001887213d9ae
        -----BEGIN PGP SIGNATURE-----
        
        iQIzBAEBCAAdFiEET1CmEUzVxpdqfxF5ZVpLAvV3hh4FAmrllHUACgkQZVpLAvV3
        hh6PkA//RQK9oGz6NhJ4watVk2p60rYbFJCTDyFXgexulhl9Lf+a90xWhKEkB4wL
        M4MsYNiN3JE2bCpwORkSPs8KxMI6zX92VkgUVGI3aNp7R4SXyJu/3CBKk12cTNTI
        50WjCe5z8WzLJn2cb/9z5Co+xhr1iwk71B9Pg96Vh9D7LIkZEpr91Squ5/H0NgjE
        5sss2RpEBYbpz39Uc3lVK0T/WP4iiXIxO7GHM6/ZSgDVAFekI1gk4Ir/ELnPwUy4
        8BmijgSiNMUEBWg2ZHMyvgywtr5MHPbK+dfUekioQqL7ZRN5ZjORfmnl6722JSdb
        wbcnoEwkISScZmYWsX5W4FHOFwaFVQLkB3pBt7X2W/hYSXuKtqXv8Bjb4XUoiVve
        Q00TqHz5S1/ydsQ5CkqFTDqapPj6hXO8RXhwDItQ0mr8aJCMX7nZNu0amGU+aI8j
        Qtl04DioddFVvbtOnmc0vagZKWQ9OnYvLUAy+jBVPrVnrns0SDuNUFDYxv4GhW0M
        Mw0BnU23ZkzRPvxqosqhjSQ27TJtcQ5wn5R/V4LIQ51GEuI5lpNXwofwamxmoM52
        pcEwMWrIj3ViitkBb3jH3cRe08ySjQwQDrdNM9LUWcPHLd18PfYIFBIfTUN+SE7x
        gcw7NVCGJglhC9innpQZU4A+PDriHs4sD5UXEwmRRIw1l6RcwRc=
        =/m45
        -----END PGP SIGNATURE-----

        """

    static let genericImage = "Fedora-Cloud-Base-Generic-45-1.4.aarch64.qcow2"
    static let genericDigest = "1632acc8bc14d45b6c9596a0acc71b070d3748d1abdcf1a519be5c983bb0286c"

    /// Signed with a throwaway RSA 2048 test key (gpg, SHA-512): a dash-escaped line, a line
    /// with trailing spaces and one with a trailing tab, which the signature does not cover.
    static let edgeCases = Data(base64Encoded: """
        LS0tLS1CRUdJTiBQR1AgU0lHTkVEIE1FU1NBR0UtLS0tLQpIYXNoOiBTSEE1MTIKCiMgY29tbWVudApTSEEyNTYgKGEucWNv\
        dzIpID0gMTExMTExMTExMTExMTExMTExMTExMTExMTExMTExMTExMTExMTExMTExMTExMTExMTExMTExMTExMTExMTExMQot\
        IC1kYXNoIGxpbmUKZnJvbSBoZXJlICAgCnRhYgkKLS0tLS1CRUdJTiBQR1AgU0lHTkFUVVJFLS0tLS0KCmlRRlBCQUVCQ2dB\
        NUZpRUVrUkJWT3FjanJ6VVhiOGdrakM3NC96NGhRUThGQW1zWnd3c2JGSUFBQUFBQUJBQU8KYldGdWRUSXNNaTQxS3pFdU1U\
        SXNNQ3d6QUFvSkVJd3UrUDgrSVVFUE1yNElBTXVENjhDYUZ2WVVsdmE4Y01yYQowUXZuMFdzVkpmdXhPZ1NVU25rUjBVNnZs\
        MEwzSm5SemJLMmt1OVdaYVU0dmdNRXQ2UmxWWHBCYjVLc0hyZDVaCldEbjVLYjE3RDF6UDhGeXZXbk5DamczQ2ZPVHVkbS9w\
        QVU5YXVxcGJzdHhuWllhWEtIWmc4SWFHeTQ5ejlWSGsKK29SN3hVZGhQRGdtTGxNdG9ZNk1NaHV4aFFtVklXSFJ0Q0F1U0tn\
        MUxDQVoxTTY4YytNNFFZT1daZG5xNHNMQQpuQ2RpTGV4dVV2SXk1b3BaUi9qTlBJeGkxUC8zRVdJMUtBeTlWeXViKzFpUUlr\
        cGZRK3RhT0w4STFOaWpraTd2CkdHNWtjdGdwUWZsK1U0dmcrNk8wQkVBc1FZZDBvS0lPKzNML3YwYkVBLzJWZ2I1VkE4cUlP\
        V09vUU9uckJwcHkKK0owPQo9WUxXcAotLS0tLUVORCBQR1AgU0lHTkFUVVJFLS0tLS0K
        """)!

    static let testKey = try! OpenPGPPublicKey(packetBody: [UInt8](Data(base64Encoded: """
        BGsZwwsBCADSAlqvLoj+a12TF9KtxQQLWhXULoU1UiSpYpV6bbcbJ/sXYfjiHxC8jakcffN/EwftyigKR8QqJtFdIwqkR/4Lr2Z7WzO1ZHZEMHg9qo83l5q0HzL0m2I4xZBOAwKdUZj6YQuJ3IJp8zBDcjk//cbhiiu8FTLrp3zwyZ3K+0dFxcU14KzQtKvKeiY9xPSgw96HjVAn4Mlxy+e9/pcTPL1me1q8RJzW2tWDXrPba0BIH0hhIiQARf5NrpoDxWri2VzS316ReJVj9erdiHWIdYXKmm2oAiAsPTbCW2viac2ZvzKMqTqOQneOCJb79fMmr/EXxwpWSocrPoG48cyIF1oHABEBAAE=
        """)!))

    static let invalid = NidoError.downloadFailed("firma della lista dei checksum non valida")
    static let unreadable = NidoError.downloadFailed("firma OpenPGP non leggibile")

    static func verify(_ text: String, keys: [OpenPGPPublicKey] = FedoraCloudImageKey.keys) throws -> String {
        try OpenPGPSignature.verifyCleartext(Data(text.utf8), keys: keys).text
    }

    @Test func embeddedKeyHasTheExpectedFingerprint() {
        #expect(FedoraCloudImageKey.key.fingerprint == "4F50A6114CD5C6976A7F1179655A4B02F577861E")
        #expect(FedoraCloudImageKey.key.modulus.count == 512)  // RSA 4096
    }

    @Test func fedoraListVerifiesAndGivesTheSignedText() throws {
        let (text, created) = try OpenPGPSignature.verifyCleartext(Data(Self.fedora.utf8), keys: FedoraCloudImageKey.keys)
        #expect(created > Date(timeIntervalSince1970: 1_767_225_600))  // 2026-01-01
        #expect(created < Date(timeIntervalSince1970: 1_798_761_600))  // 2027-01-01
        #expect(text.hasPrefix("# Fedora-Cloud-Base-AmazonEC2-45-1.4.aarch64.raw.xz: 567490936 bytes\n"))
        #expect(!text.contains("PGP"))
        #expect(Checksums.parseBSD(text, algorithm: .sha256)[Self.genericImage] == Self.genericDigest)
        // CRLF line ends verify the same.
        #expect(try Self.verify(Self.fedora.replacingOccurrences(of: "\n", with: "\r\n")) == text)
    }

    @Test func aChangedLineIsRefused() {
        let changed = Self.fedora.replacingOccurrences(of: Self.genericDigest, with: "0" + Self.genericDigest.dropFirst())
        #expect(changed != Self.fedora)
        #expect(throws: Self.invalid) { try Self.verify(changed) }
        let added = Self.fedora.replacingOccurrences(
            of: "-----BEGIN PGP SIGNATURE-----", with: "SHA256 (x.qcow2) = \(Self.genericDigest)\n-----BEGIN PGP SIGNATURE-----")
        #expect(throws: Self.invalid) { try Self.verify(added) }
    }

    /// Text outside the signed part is never returned nor parsed: such a file is refused whole.
    @Test func textAroundTheSignedPartIsRefused() {
        let line = "SHA256 (\(Self.genericImage)) = \(String(repeating: "0", count: 64))\n"
        #expect(throws: Self.unreadable) { try Self.verify(line + Self.fedora) }
        #expect(throws: Self.unreadable) { try Self.verify(Self.fedora + line) }
        #expect(throws: Self.unreadable) { try Self.verify(Self.fedora + Self.fedora) }
        // Armor headers other than Hash, or a Hash the signature can't use.
        #expect(throws: Self.unreadable) {
            try Self.verify(Self.fedora.replacingOccurrences(of: "Hash: SHA256\n", with: "Hash: SHA256\nComment: x\n"))
        }
        #expect(throws: Self.unreadable) {
            try Self.verify(Self.fedora.replacingOccurrences(of: "Hash: SHA256\n", with: "Hash: MD5\n"))
        }
        // A line starting with a dash that isn't dash-escaped.
        #expect(throws: Self.unreadable) {
            try Self.verify(Self.fedora.replacingOccurrences(of: "# Fedora-Cloud-Base-GCE", with: "-# Fedora-Cloud-Base-GCE"))
        }
    }

    @Test func notSignedInPlaceIsMissing() {
        let missing = NidoError.downloadFailed("firma della lista dei checksum assente")
        #expect(throws: missing) { try Self.verify("SHA256 (\(Self.genericImage)) = \(Self.genericDigest)\n") }
        #expect(throws: missing) { try Self.verify("") }
        #expect(throws: NidoError.self) { try Self.verify("-----BEGIN PGP SIGNED MESSAGE-----\nHash: SHA256\n\nx\n") }
    }

    @Test func anotherKeyIsNamed() throws {
        do {
            _ = try Self.verify(Self.fedora, keys: UbuntuCloudImageKey.keys)
            Issue.record("a list by another key must be refused")
        } catch NidoError.downloadFailed(let reason) {
            #expect(reason.contains("chiave che Nido non conosce (") && reason.contains("F577861E)"))
        }
    }

    /// Dash escaping and trailing whitespace (RFC 4880 §7.1): the text comes back unescaped,
    /// without the trailing whitespace, and the signature (type 0x01, SHA-512) verifies.
    @Test func dashEscapesAndTrailingWhitespace() throws {
        let (text, _) = try OpenPGPSignature.verifyCleartext(Self.edgeCases, keys: [Self.testKey])
        #expect(text == "# comment\nSHA256 (a.qcow2) = \(String(repeating: "1", count: 64))\n-dash line\nfrom here\ntab")
        // Trailing whitespace isn't signed: more of it still verifies, a changed word doesn't.
        let original = String(decoding: Self.edgeCases, as: UTF8.self)
        #expect(try Self.verify(original.replacingOccurrences(of: "from here   \n", with: "from here\n"), keys: [Self.testKey]) == text)
        #expect(throws: Self.invalid) {
            try Self.verify(original.replacingOccurrences(of: "from here", with: "from there"), keys: [Self.testKey])
        }
        // The detached form refuses a text signature, the cleartext form a binary one.
        #expect(throws: NidoError.self) {
            try OpenPGPSignature.verify(Data(original.utf8), of: Data(text.utf8), keys: [Self.testKey])
        }
    }
}
