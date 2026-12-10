// SPDX-License-Identifier: Apache-2.0
import Foundation
import NidoCore

/// `nido audio on|off <vm> [--microphone]` (#25): the logic, testable without ArgumentParser.
extension CLISupport {
    /// Changes a stopped Linux VM's sound from its next start: `setting` nil turns it off.
    public static func audioSet(vm: String, setting: GuestAudio?, paths: NidoPaths) throws -> String {
        let name = try VMName(vm)
        let bundle = try VMBundle.open(name, paths: paths)
        let shown = name.rawValue
        var was: GuestAudio?
        _ = try editStoppedConfig(bundle, name) { config in
            was = config.audio
            try GuestAudio.set(setting, on: &config, bundle: bundle)
        }
        let kernel = L10n.string("The VM’s kernel needs sound support: Debian’s cloud kernel has none. In a Debian VM, run this once, restart it, then add your user to the audio group (sudo usermod -aG audio $USER):")
            + "\n  " + LinuxDistribution.debianGenericKernelCommand
        switch (setting, was) {
        case (nil, nil): return L10n.string("\(shown) has no sound.")
        case (nil, _): return L10n.string("\(shown) starts without sound from now on.")
        case (let new?, let old) where new == old: return L10n.string("\(shown) already has this sound setting.")
        case (.output?, _): return L10n.string("\(shown) plays sound on the Mac from its next start.") + "\n" + kernel
        case (.outputAndMicrophone?, _):
            return L10n.string("\(shown) plays sound on the Mac and hears its microphone from its next start. macOS asks once whether Nido may use the microphone.")
                + "\n" + kernel
        }
    }
}
