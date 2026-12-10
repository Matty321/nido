// SPDX-License-Identifier: Apache-2.0
import ArgumentParser
import Darwin
import Foundation
import NidoCLI
import NidoCore

struct NetCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "net",
        abstract: L10n.string("Manage a VM’s controlled network: allowed domains and connection log."),
        discussion: L10n.string("Changes apply within seconds, even while the VM is running. Adding a domain asks for Touch ID or the Mac password; removing one doesn’t."),
        subcommands: [List.self, Log.self, Allow.self, Deny.self, Reset.self, Forward.self, Private.self, HostOnly.self]
    )

    struct HostOnly: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "host-only",
            abstract: L10n.string("Give a stopped Linux VM a network card that reaches only the Mac, or take it away."),
            discussion: L10n.string("The card is on a network of its own, 10.98.N.0/24: the Mac is .1, the VM .2. The Mac reaches services in the VM without port forwards; the VM reaches no internet and no other VM through it. Off by default."),
            subcommands: [On.self, Off.self]
        )

        struct On: ParsableCommand {
            static let configuration = CommandConfiguration(
                commandName: "on", abstract: L10n.string("Give a stopped Linux VM a host-only network and print its addresses."))

            @Argument(help: ArgumentHelp(L10n.string("VM name.")))
            var vm: String

            func run() throws {
                print(try CLISupport.netHostOnly(vm: vm, on: true, paths: try CLISupport.preparedPaths()))
            }
        }

        struct Off: ParsableCommand {
            static let configuration = CommandConfiguration(
                commandName: "off", abstract: L10n.string("Take a stopped VM’s host-only network away."))

            @Argument(help: ArgumentHelp(L10n.string("VM name.")))
            var vm: String

            func run() throws {
                print(try CLISupport.netHostOnly(vm: vm, on: false, paths: try CLISupport.preparedPaths()))
            }
        }
    }

    struct Private: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "private",
            abstract: L10n.string("Put a stopped Linux VM on Nido’s private network, or take it off."),
            discussion: L10n.string("The VMs on the private network reach each other on 10.97.0.0/24 through a second network card: no internet, no Mac, nothing else of the LAN. Off by default."),
            subcommands: [On.self, Off.self]
        )

        struct On: ParsableCommand {
            static let configuration = CommandConfiguration(
                commandName: "on", abstract: L10n.string("Put a stopped Linux VM on the private network and print its address."))

            @Argument(help: ArgumentHelp(L10n.string("VM name.")))
            var vm: String

            func run() throws {
                print(try CLISupport.netPrivate(vm: vm, on: true, paths: try CLISupport.preparedPaths()))
            }
        }

        struct Off: ParsableCommand {
            static let configuration = CommandConfiguration(
                commandName: "off", abstract: L10n.string("Take a stopped VM off the private network."))

            @Argument(help: ArgumentHelp(L10n.string("VM name.")))
            var vm: String

            func run() throws {
                print(try CLISupport.netPrivate(vm: vm, on: false, paths: try CLISupport.preparedPaths()))
            }
        }
    }

    /// Touch ID can be asked only from a terminal someone is using.
    static var isInteractive: Bool { isatty(STDIN_FILENO) == 1 }

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "list", abstract: L10n.string("List a VM’s allowed domains."))

        @Argument(help: ArgumentHelp(L10n.string("VM name.")))
        var vm: String

        func run() throws {
            print(try CLISupport.netList(vm: vm, paths: try CLISupport.preparedPaths()))
        }
    }

    struct Log: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "log", abstract: L10n.string("Show a VM’s connection log (never what the connections carry)."))

        @Argument(help: ArgumentHelp(L10n.string("VM name.")))
        var vm: String

        @Flag(help: ArgumentHelp(L10n.string("Only blocks and cut connections.")))
        var blocked = false

        @Flag(help: ArgumentHelp(L10n.string("Include local noise (IPv6 multicast and link-local, broadcast), normally hidden.")))
        var all = false

        func run() throws {
            print(try CLISupport.netLog(
                vm: vm, paths: try CLISupport.preparedPaths(), blockedOnly: blocked, includeNoise: all))
        }
    }

    struct Allow: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "allow", abstract: L10n.string("Allow a domain for a VM (asks for Touch ID or the Mac password)."),
            discussion: L10n.string("example.com allows only that name; *.example.com also its subdomains. A broad wildcard (such as *.example.com or *.co.uk) asks for confirmation first."))

        @Argument(help: ArgumentHelp(L10n.string("VM name.")))
        var vm: String

        @Argument(help: ArgumentHelp(L10n.string("Domain, for example deb.debian.org or *.debian.org.")))
        var domain: String

        func run() async throws {
            print(try await CLISupport.netAllow(
                vm: vm, domain: domain, paths: try CLISupport.preparedPaths(), interactive: NetCommand.isInteractive,
                confirm: Terminal.confirm, authenticator: LocalOwnerAuthenticator()))
        }
    }

    struct Deny: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "deny", abstract: L10n.string("Remove a domain from a VM’s allowed domains; its open connections are cut."))

        @Argument(help: ArgumentHelp(L10n.string("VM name.")))
        var vm: String

        @Argument(help: ArgumentHelp(L10n.string("Domain, written as in nido net list.")))
        var domain: String

        func run() throws {
            print(try CLISupport.netDeny(vm: vm, domain: domain, paths: try CLISupport.preparedPaths()))
        }
    }

    struct Reset: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "reset",
            abstract: L10n.string("Reset a VM’s allowed domains to its system’s base list (asks for confirmation and Touch ID)."),
            discussion: L10n.string("Use it when egress.json is damaged: Nido doesn’t use the file and won’t overwrite it on its own."))

        @Argument(help: ArgumentHelp(L10n.string("VM name.")))
        var vm: String

        func run() async throws {
            print(try await CLISupport.netReset(
                vm: vm, paths: try CLISupport.preparedPaths(), interactive: NetCommand.isInteractive,
                confirm: Terminal.confirm, authenticator: LocalOwnerAuthenticator()))
        }
    }
    struct Forward: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "forward",
            abstract: L10n.string("Manage a VM’s port forwards: guest ports the Mac reaches on 127.0.0.1."),
            discussion: L10n.string("Forwards apply only on the controlled network and change only while the VM is stopped."),
            subcommands: [List.self, Add.self, Remove.self]
        )

        struct List: ParsableCommand {
            static let configuration = CommandConfiguration(
                commandName: "list", abstract: L10n.string("List a VM’s port forwards."))

            @Argument(help: ArgumentHelp(L10n.string("VM name.")))
            var vm: String

            func run() throws {
                print(try CLISupport.netForwardList(vm: vm, paths: try CLISupport.preparedPaths()))
            }
        }

        struct Add: ParsableCommand {
            static let configuration = CommandConfiguration(
                commandName: "add", abstract: L10n.string("Forward a Mac port on 127.0.0.1 to a port of a stopped VM."))

            @Argument(help: ArgumentHelp(L10n.string("VM name.")))
            var vm: String

            @Argument(help: ArgumentHelp(L10n.string("Mac port and guest port, for example 8080:80 (Mac ports from 1024).")))
            var ports: String

            func run() throws {
                print(try CLISupport.netForwardAdd(vm: vm, spec: ports, paths: try CLISupport.preparedPaths()))
            }
        }

        struct Remove: ParsableCommand {
            static let configuration = CommandConfiguration(
                commandName: "remove", abstract: L10n.string("Stop forwarding a Mac port to a stopped VM."))

            @Argument(help: ArgumentHelp(L10n.string("VM name.")))
            var vm: String

            @Argument(help: ArgumentHelp(L10n.string("Mac port of the forward, as in nido net forward list.")))
            var macPort: String

            func run() throws {
                print(try CLISupport.netForwardRemove(vm: vm, macPort: macPort, paths: try CLISupport.preparedPaths()))
            }
        }
    }
}
