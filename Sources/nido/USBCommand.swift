// SPDX-License-Identifier: Apache-2.0
import ArgumentParser
import NidoCLI
import NidoCore

/// `nido usb` (#14): USB devices of the Mac for Linux VMs running in the app, on macOS 27.
struct USBCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "usb",
        abstract: L10n.string("Give a USB device of the Mac to a Linux VM running in the app, and take it back (macOS 27)."),
        subcommands: [List.self, Attach.self, Detach.self, On.self, Off.self]
    )

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "list", abstract: L10n.string("List the USB devices given to Nido and the VM holding each."))

        func run() throws {
            print(try CLISupport.usbList())
        }
    }

    struct Attach: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "attach", abstract: L10n.string("Attach a USB device to a Linux VM running in the app."))

        @Argument(help: ArgumentHelp(L10n.string("VM name.")))
        var vm: String

        @Argument(help: ArgumentHelp(L10n.string("Device: its ID from nido usb list, the start of it, or its name.")))
        var device: String

        func run() throws {
            print(try CLISupport.usbAttach(vm: vm, device: device, paths: try CLISupport.preparedPaths()))
        }
    }

    struct Detach: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "detach", abstract: L10n.string("Detach a USB device from a VM."))

        @Argument(help: ArgumentHelp(L10n.string("VM name.")))
        var vm: String

        @Argument(help: ArgumentHelp(L10n.string("Device: its ID from nido usb list, the start of it, or its name.")))
        var device: String

        func run() throws {
            print(try CLISupport.usbDetach(vm: vm, device: device, paths: try CLISupport.preparedPaths()))
        }
    }

    struct On: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "on", abstract: L10n.string("Give a stopped Linux VM a USB controller from its next start."))

        @Argument(help: ArgumentHelp(L10n.string("VM name.")))
        var vm: String

        func run() throws {
            print(try CLISupport.usbSet(vm: vm, on: true, paths: try CLISupport.preparedPaths()))
        }
    }

    struct Off: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "off", abstract: L10n.string("Start a stopped VM without a USB controller."))

        @Argument(help: ArgumentHelp(L10n.string("VM name.")))
        var vm: String

        func run() throws {
            print(try CLISupport.usbSet(vm: vm, on: false, paths: try CLISupport.preparedPaths()))
        }
    }
}
