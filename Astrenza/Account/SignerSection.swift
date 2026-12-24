import RemoteSigner
import SignerCore
import SwiftUI

/// The settings' "Remote signer" of an account that has one: where it is asked, whether it answers, and disconnecting it.
struct SignerSection: View {
  let writer: AccountWriter
  @State private var asksToDisconnect = false
  @State private var problem: String?

  private var remote: RemoteSignerModel { writer.remote }

  var body: some View {
    Section {
      Label("This account writes with a remote signer", systemImage: "key.radiowaves.forward")
        .accessibilityIdentifier("settings.signer")
      ForEach(remote.relays ?? [], id: \.self) { relay in
        LabeledContent("Relay") { relay.isOnThisDevice ? Text("On this iPhone") : Text(verbatim: relay.shownHost) }
          .accessibilityIdentifier("settings.signer.relay")
      }
      condition
      Button("Ask it again") { Task { await remote.check() } }
        .disabled(remote.isChecking)
        .accessibilityIdentifier("settings.signer.check")
      Button("Disconnect", role: .destructive) { asksToDisconnect = true }
        .accessibilityIdentifier("settings.signer.disconnect")
        .confirmationDialog("Disconnect the signer?", isPresented: $asksToDisconnect, titleVisibility: .visible) {
          Button("Disconnect", role: .destructive) { Task { await disconnect() } }
        } message: {
          Text(
            """
            The account stays open and can only read, until you connect a signer again. Your messages leave this \
            device: a signer can open them again, but not the drafts of messages, nor those that were not sent yet. \
            Your signer is not told: remove Astrenza there too.
            """)
        }
      if let problem {
        Label(problem, systemImage: "xmark.octagon")
          .foregroundStyle(.red)
          .accessibilityElement(children: .combine)
      }
    } header: {
      Text("Remote signer")
    } footer: {
      Text(
        """
        The private key stays in the signer. Everything this account writes is sent there first, to be signed, and \
        its messages to be encrypted and read.
        """)
    }
  }

  @ViewBuilder private var condition: some View {
    Group {
      switch remote.condition {
      case _ where remote.isChecking, .asking:
        HStack(spacing: 10) {
          ProgressView()
          Text("Asking the signer…")
        }
        .foregroundStyle(.secondary)
      case .answers:
        Label("The signer answers", systemImage: "checkmark.circle")
      case .fails(let failure):
        Label(failure.message, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("settings.signer.condition")
  }

  private func disconnect() async {
    do {
      try await writer.removeKey()
    } catch {
      problem = String(
        localized: "The connection could not be removed from this device's Keychain. Unlock the device and try again.")
    }
  }
}
