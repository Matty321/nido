# Exploration: bridged networking (#30)

Status: exploration only, nothing shipped. Written on 2026-12-10 from Apple's public documentation and developer forums; the points marked *unverified* were not tried on a Mac.

## What it is

A bridged VM (`VZBridgedNetworkDeviceAttachment` on one of `VZBridgedNetworkInterface.networkInterfaces`) sends its frames straight to a physical interface of the Mac (Ethernet or Wi-Fi). On the LAN it looks like one more device: its own MAC address, an address from the LAN's DHCP server, reachable by name or address from every other device.

Nido has three networks today, none of them bridged: the controlled network (`gvproxy` and the egress filter, default), Apple's NAT (when the controlled network is off), and the private (#12) and host-only (#24) networks, both vmnet host mode with Nido's own frame relay. None puts the VM on the LAN.

## What it needs

- **The entitlement `com.apple.vm.networking`.** Apple's documentation: "To use this attachment, your app must have the com.apple.vm.networking entitlement." The same entitlement covers vmnet's bridged and shared modes. `VZVirtualMachineConfiguration.validate()` fails without it, even as root (DTS answer on the forums).
- **A managed capability.** It is not in Xcode's list for every team: the developer applies to Apple for the "VM Networking" capability, and once granted it appears on the App ID and in its provisioning profiles. Apple's engineers have said on the forums that it was meant for sandboxed VM apps on the Mac App Store, and that a request for an app distributed outside the store is harder to justify.
- **A provisioning profile in the signed bundle.** As for USB passthrough (#14), a restricted entitlement is honoured only with the profile that grants it; with an ad hoc signature AMFI kills the process at launch (already seen in M3d, see `SECURITY.md`). So:
  - builds from source (ad hoc) could never use it;
  - the `nido` command-line tool has no bundle to carry a profile, so a bridged VM would start only from the app, as USB passthrough already does, or through a helper inside `Nido.app` that the CLI asks.

### Request steps (to do only if the decision below changes)

1. In the developer account, open Certificates, Identifiers & Profiles, then the App ID `io.gitlab.pichierri.Nido`, and look for the capability request for VM Networking (*unverified*: Apple's forms move; DTS can point to the current one).
2. Say what it is for. Name the open-source VM app distributed with Developer ID. Describe bridged networking as an explicit per-VM opt-in, off by default and never combined with the controlled network.
3. After approval, enable the capability on the App ID, regenerate the Developer ID profile, and embed it as `build-app.sh` already does for USB.
4. Add the entitlement to `Nido.entitlements` only in builds with that profile, and extend `build-app.sh`'s exact-entitlements check.

## What a bridged VM would expose

- **The guest's services are on the LAN.** Anything the guest listens on (SSH, a dev server, a database bound to `0.0.0.0`) is reachable from every device on the network: phones, other computers, a café's Wi-Fi guests. Port forwards (`127.0.0.1` only) and the host-only network (the Mac only) never do that.
- **The guest reaches the LAN directly.** Printers, NAS, routers' admin pages, other people's machines. The Mac's own firewall doesn't apply: the frames never go through the Mac's IP stack.
- **The controlled network doesn't apply.** The egress filter sits in `gvproxy`'s path. A bridged card bypasses it entirely, Internet included (through the LAN's router). A VM with both would have a filtered card and an unfiltered one, which defeats the filter, so the two must be mutually exclusive.
- **The VM is a visible device.** Its MAC address (locally administered, random per VM) and DHCP host name appear in the router's lists and logs. On managed networks, 802.1X or port security may block it or raise an alert.
- **Wi-Fi caveats** (*unverified*). Many access points accept one MAC address per station. Bridging over Wi-Fi then works only partly (ARP and DHCP problems are commonly reported). Ethernet behaves as expected.

## Recommendation

**Later, and only on request.** The cases people ask bridging for are covered without the LAN exposure:
- reach the VM from the Mac: the host-only network (#24) or port forwards;
- reach other VMs: the private network (#12);
- download from the Internet: the controlled network.

What remains is "another device on the LAN must reach the VM", which is exactly the exposure above. If that need comes up:
1. Ask Apple for the capability.
2. Ship bridging as a per-VM switch in the app only, off by default, refused while the controlled network is on.
3. Show a warning naming the interface and what the LAN can reach.
4. Never carry the switch over to clones, templates or imports.

Sources: Apple, `VZBridgedNetworkDeviceAttachment` documentation; Apple Developer Forums threads 656411, 729686, 826711, 834822, 850614 and 854840 (requests for and use of `com.apple.vm.networking`).
