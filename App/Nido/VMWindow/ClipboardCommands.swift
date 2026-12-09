// SPDX-License-Identifier: Apache-2.0
import AppKit
import SwiftUI

/// The Mac's clipboard as the VM window's Edit commands use it (text only).
@MainActor
protocol TextPasteboard: AnyObject {
    /// The plain text on the clipboard, nil when there is none.
    func string() -> String?
    /// Replaces the clipboard's contents with `string`.
    func setString(_ string: String)
}

/// `NSPasteboard.general`.
@MainActor
final class SystemTextPasteboard: TextPasteboard {
    func string() -> String? { NSPasteboard.general.string(forType: .string) }

    func setString(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}

extension FocusedValues {
    /// The model of the VM window in front (its Edit commands act on it).
    @Entry var vmWindow: VMWindowModel?
}

/// Edit menu, after the pasteboard items: "Send Mac Clipboard to VM" and "Copy VM Clipboard to
/// Mac" for the VM window in front. Enabled only for a macOS VM with clipboard sharing on
/// (Settings › Agent) that runs; nothing is ever copied without one of these commands.
struct ClipboardCommands: Commands {
    @FocusedValue(\.vmWindow) private var window

    var body: some Commands {
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Send Mac Clipboard to VM") {
                guard let window else { return }
                Task { await window.sendMacClipboardToVM() }
            }
            .disabled(!(window?.canShareClipboard ?? false))
            Button("Copy VM Clipboard to Mac") {
                guard let window else { return }
                Task { await window.copyVMClipboardToMac() }
            }
            .disabled(!(window?.canShareClipboard ?? false))
        }
    }
}
