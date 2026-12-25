import AccountKeys
import Observation
import SwiftUI
import Sync

/// Adding the account's private key to a read-only account, and taking it away again (docs/spec.md, "Signing in").
@MainActor @Observable
final class PrivateKeyModel {
  /// What was typed. It is emptied by every try, so no key stays behind in the field.
  var entry = "" {
    didSet { if !entry.isEmpty { problem = nil } }
  }
  /// Why the last try changed nothing; never repeats the entry.
  private(set) var problem: String?
  /// The screen that connects a remote signer. `SigningSettingsView` shows it: the button that opens it goes with the
  /// change.
  var connecting: SignerPairingModel? {
    didSet { if connecting !== oldValue { oldValue?.stop() } }
  }
  @ObservationIgnored let writer: AccountWriter

  init(writer: AccountWriter) {
    self.writer = writer
  }

  /// Opens the screen for a signer, which must sign for this account.
  func connectSigner() {
    problem = nil
    connecting = SignerPairingModel(backend: writer.backend) { [writer] paired in
      guard paired.account == writer.account else {
        return String(localized: "This signer signs for another account. Nothing was changed.")
      }
      // On its own: what waited for the signer ends with the screen, which closes meanwhile.
      return await Task {
        do {
          try await writer.keep(.signer(paired))
          return nil
        } catch {
          return String(
            localized: "The connection could not be saved in this device's Keychain. Unlock the device and try again.")
        }
      }.value
    }
  }

  func add() async {
    let key = AccountEntry.privateKey(entry)
    entry = ""
    guard let key else {
      problem = String(localized: "This is not a whole, valid private key (nsec). Copy it again.")
      return
    }
    do {
      try await writer.addKey(key)
      problem = nil
    } catch {
      problem = Self.message(error)
    }
  }

  func remove() async {
    do {
      try await writer.removeKey()
      problem = nil
    } catch {
      problem = String(
        localized: "The key could not be removed from this device's Keychain. Unlock the device and try again.")
    }
  }

  private static func message(_ error: AccountKeyError) -> String {
    switch error {
    case .wrongAccount: String(localized: "This private key belongs to another account. It was not saved.")
    case .noKey, .keychain:
      String(localized: "The key could not be saved in this device's Keychain. Unlock the device and try again.")
    }
  }
}

/// The settings' "Private key", or "Remote signer" for an account that has one. The key itself is never shown, copied or
/// exported.
struct PrivateKeySection: View {
  @Bindable var model: PrivateKeyModel
  @State private var asksToRemove = false

  var body: some View {
    if model.writer.signing == .remote { SignerSection(writer: model.writer) } else { keySection }
  }

  private var keySection: some View {
    Section {
      if model.writer.canWrite {
        Label("This account can write", systemImage: "key.fill")
          .accessibilityIdentifier("settings.hasKey")
        Button("Remove private key", role: .destructive) { asksToRemove = true }
          .accessibilityIdentifier("settings.removeKey")
          .confirmationDialog("Remove the private key?", isPresented: $asksToRemove, titleVisibility: .visible) {
            Button("Remove private key", role: .destructive) { Task { await model.remove() } }
          } message: {
            Text(
              """
              The account stays open and can only read. The key is deleted from this device: to write again you \
              need your own copy of it. Your messages leave this device too. With the key they can be read again, \
              but not the drafts of messages, nor those that were not sent yet.
              """)
          }
      } else {
        SecureField("nsec of this account", text: $model.entry)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .keyboardType(.asciiCapable)
          .submitLabel(.done)
          .onSubmit { Task { await model.add() } }
          .privacySensitive()
          .accessibilityIdentifier("settings.key")
        Button("Add private key") { Task { await model.add() } }
          .disabled(model.entry.isEmpty)
          .accessibilityIdentifier("settings.addKey")
        Button("Connect a signer") { model.connectSigner() }
          .accessibilityIdentifier("settings.connectSigner")
      }
      if let problem = model.problem {
        Label(problem, systemImage: "xmark.octagon")
          .foregroundStyle(.red)
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("settings.keyProblem")
      }
    } header: {
      Text("Private key")
    } footer: {
      Text(
        model.writer.canWrite
          ? "The key is kept in this device's Keychain. Astrenza never shows it and never sends it anywhere."
          : """
          This account is read-only. With its private key it can post, reply, react and repost. The key is kept in \
          this device's Keychain and never shown. With a remote signer it can do the same, and the key stays there.
          """)
    }
  }
}
