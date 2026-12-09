// SPDX-License-Identifier: Apache-2.0

/// Where dnf gets Fedora's packages in a new Fedora VM. Fedora's repositories name only a
/// metalink (`mirrors.fedoraproject.org`), which lists about a hundred mirrors picked by
/// location: the controlled network can't name them in advance. This dnf5 override (a file in
/// `/etc/dnf/repos.override.d`, which changes the settings of repositories defined elsewhere)
/// gives `fedora` and `updates` one fixed mirror as `baseurl` and clears their metalink: with a
/// metalink dnf5 ignores the baseurl and tries only the metalink's mirrors (seen on 2026-12-09
/// in a throwaway Fedora 45 VM: none allowed, the first-boot packages failed). Every package is
/// still checked against Fedora's key; without the metalink nothing checks that the mirror's
/// metadata is current (Fedora doesn't sign it), so a mirror could hold the VM on older,
/// validly signed packages. `mirrors.kernel.org` (kernel.org's mirror, run by the Linux
/// Foundation, over HTTPS) is the user's choice of 2026-12-09, knowing this. The openh264
/// repository (Cisco's codec builds, from another host) is turned off; the user can turn it
/// back on. The mirror is in `EgressPolicy.fedoraBase`. Only through the seed of a new VM.
public enum FedoraRepos {
    public static let mirror = "mirrors.kernel.org"
    public static let path = "/etc/dnf/repos.override.d/50-nido.repo"
    public static let content = """
        # Nido: Fedora's packages from one mirror the controlled network allows.
        [fedora]
        baseurl=https://\(mirror)/fedora/releases/$releasever/Everything/$basearch/os/
        metalink=
        [updates]
        baseurl=https://\(mirror)/fedora/updates/$releasever/Everything/$basearch/
        metalink=
        [fedora-cisco-openh264]
        enabled=0

        """
    /// Mode of the file.
    static let fileMode = "0644"
}
