// SPDX-License-Identifier: Apache-2.0
import NidoCore
import SwiftUI

/// S08 Network: the switch of the controlled network, the allowed domains and the reset, then the
/// port forwards (#9), then the private network (#12).
struct NetworkSettingsSection: View {
    @Bindable var model: NetworkSettingsModel

    var body: some View {
        Group {
            NidoToggleRow(
                verbatim: String(localized: "Controlled network"),
                explanation: model.toggleExplanation,
                isOn: Binding(get: { model.controlled }, set: { model.requestToggle($0) }),
                isLocked: model.isLocked)
                .accessibilityIdentifier("network-toggle")
            if let message = model.message {
                NidoNotice(kind: model.messageIsError ? .error : .info, verbatim: message, identifier: "network-settings-message")
            }
            list
            if model.showsForwards { forwardRows }
            if model.showsPrivateNetwork { privateRows }
        }
        .task { await model.load() }
        .sheet(isPresented: Binding(get: { model.pendingToggle != nil }, set: { if !$0 { model.cancelToggle() } })) {
            let sheet = model.toggleSheet
            NidoConfirmSheet(
                verbatim: sheet.title, message: sheet.message, actionLabel: sheet.action,
                actionKind: model.pendingToggle == false ? .destructive : .primary,
                onCancel: { model.cancelToggle() },
                onConfirm: { Task { await model.confirmToggle() } })
        }
        .sheet(isPresented: Binding(get: { model.pendingBroad != nil }, set: { if !$0 { model.cancelBroad() } })) {
            if let pattern = model.pendingBroad {
                NidoConfirmSheet(
                    verbatim: String(localized: "Add \(pattern.description)?", comment: "%@ is a domain or a wildcard."),
                    message: model.broadWarning(pattern),
                    actionLabel: String(localized: "Add Anyway"), actionKind: .destructive,
                    onCancel: { model.cancelBroad() },
                    onConfirm: { Task { await model.confirmBroad() } })
            }
        }
        .sheet(isPresented: Binding(get: { model.pendingReset }, set: { if !$0 { model.cancelReset() } })) {
            NidoConfirmSheet(
                verbatim: model.resetTitle, message: model.resetMessage,
                actionLabel: String(localized: "Reset", comment: "Resets a list to its base list."),
                onCancel: { model.cancelReset() },
                onConfirm: { Task { await model.confirmReset() } })
        }
    }

    @ViewBuilder private var list: some View {
        if model.isMalformed {
            NidoNotice(kind: .error, verbatim: String(localized: "Invalid domain list"), detail: model.malformedHint,
                       identifier: "network-settings-malformed")
        } else if model.patterns.isEmpty {
            NidoInfoRow(label: "No allowed domains", note: "The VM can’t reach any site. \(model.listIntro)") {
                EmptyView()
            }
            .accessibilityIdentifier("network-domains-empty")
        } else {
            ForEach(model.patterns, id: \.self) { pattern in
                NidoInfoRow(verbatim: pattern.description, note: note(pattern)) {
                    NidoButton(label: Text("Remove (domain)", comment: "Takes a domain off the list.")) {
                        Task { await model.remove(pattern) }
                    }
                        .disabled(model.isBusy)
                        .accessibilityIdentifier("network-remove-\(pattern.description)")
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("network-domain-\(pattern.description)")
            }
        }
        NidoTextFieldRow(
            label: "Add a domain",
            note: "\(model.listIntro) Adding asks for Touch ID or the Mac password; removing doesn’t.",
            placeholder: "example.com", text: $model.newDomain, identifier: "network-new-domain")
            .onSubmit { Task { await model.addDomain() } }
        HStack(spacing: Theme.Space.m) {
            NidoButton(verbatim: model.resetLabel) { model.requestReset() }
                .disabled(model.isBusy)
                .accessibilityIdentifier("network-reset")
            Spacer(minLength: 0)
            NidoButton("Add…", kind: .primary) { Task { await model.addDomain() } }
                .disabled(model.isBusy || model.newDomain.trimmingCharacters(in: .whitespaces).isEmpty || model.isMalformed)
                .accessibilityIdentifier("network-add")
        }
    }

    // MARK: - Port forwards

    @ViewBuilder private var forwardRows: some View {
        NidoInfoRow(verbatim: String(localized: "Port forwards"), note: model.forwardsNote) { EmptyView() }
            .accessibilityIdentifier("network-forwards")
        ForEach(model.forwards, id: \.hostPort) { forward in
            NidoInfoRow(verbatim: "127.0.0.1:\(forward.hostPort) → \(forward.guestPort)",
                        note: String(localized: "Mac port \(String(forward.hostPort)), port \(String(forward.guestPort)) of the VM.",
                                     comment: "A Mac port, then a port of the VM.")) {
                NidoButton(label: Text("Remove (forward)", comment: "Takes a port forward off the list.")) {
                    Task { await model.removeForward(forward.hostPort) }
                }
                    .disabled(model.isBusy || model.isLocked)
                    .accessibilityIdentifier("network-forward-remove-\(forward.hostPort)")
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("network-forward-\(forward.hostPort)")
        }
        if model.canEditForwards {
            NidoTextFieldRow(
                label: "Mac port", note: "From 1024 to 65535, on 127.0.0.1 only.",
                placeholder: "8080", text: $model.newHostPort, identifier: "network-forward-mac-port")
                .onSubmit { Task { await model.addForward() } }
            NidoTextFieldRow(
                label: "VM port", note: "The port a service listens on inside the VM.",
                placeholder: "80", text: $model.newGuestPort, identifier: "network-forward-vm-port")
                .onSubmit { Task { await model.addForward() } }
            HStack(spacing: Theme.Space.m) {
                Spacer(minLength: 0)
                NidoButton(label: Text("Add Forward"), kind: .primary) { Task { await model.addForward() } }
                    .disabled(model.isBusy || model.newHostPort.isEmpty || model.newGuestPort.isEmpty)
                    .accessibilityIdentifier("network-forward-add")
            }
        }
    }

    // MARK: - Private network

    @ViewBuilder private var privateRows: some View {
        NidoToggleRow(
            verbatim: String(localized: "Private network"),
            explanation: model.privateNetworkNote,
            isOn: Binding(get: { model.privateMember != nil }, set: { on in Task { await model.setPrivateNetwork(on) } }),
            isLocked: model.isLocked)
            .accessibilityIdentifier("network-private-toggle")
        if let command = model.privateGuestCommand {
            Text(verbatim: command)
                .font(.system(size: Theme.TypeSize.caption, design: .monospaced))
                .foregroundStyle(Theme.Color.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("network-private-command")
        }
    }

    private func note(_ pattern: DomainPattern) -> String {
        if pattern.isWildcard {
            return String(localized: "\(pattern.name) and every subdomain of it.", comment: "%@ is a domain.")
        }
        return EgressPolicy.base.allow.contains(pattern)
            ? String(localized: "On the base list.") : String(localized: "Only this name.")
    }
}
