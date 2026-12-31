import AccountKeys
import NostrKit
import SwiftUI
import ZapCore

/// The settings' way to the wallet: for an account that can zap, or has something of a wallet here.
struct ZapSettingsLink: View {
  let writer: AccountWriter

  var body: some View {
    let wallet = writer.wallet
    if ZapFeature.isOn, writer.canWrite || wallet.connected != nil || !wallet.payments.isEmpty {
      SettingsLink(.zaps, "Wallet and zaps", systemImage: "bolt")
        .badge(wallet.payments.count)
    }
  }
}

/// "Wallet and zaps" (docs/spec.md, "Settings"): the connected wallet, the limit for one zap, and the payments whose end
/// is not known.
struct ZapSettingsView: View {
  let writer: AccountWriter

  @State private var limitIsNotSaved = false

  /// In satoshis; at 0 the app always asks again.
  private static let limits: [Int64] = [0, 100, 500, 1_000, 5_000, 10_000, 50_000]

  private var wallet: WalletModel { writer.wallet }

  var body: some View {
    Form {
      if !wallet.payments.isEmpty { payments }
      if let connected = wallet.connected {
        ConnectedWalletSection(wallet: wallet, connected: connected)
        limit
      } else {
        ConnectWalletSection(wallet: wallet)
      }
    }
    .navigationTitle("Wallet and zaps")
    .navigationBarTitleDisplayMode(.inline)
  }

  private var payments: some View {
    ForEach(wallet.payments) { payment in
      Section {
        OpenPaymentHead(payment: payment, writer: writer)
        OpenPaymentRows(payment: payment, wallet: wallet)
      } header: {
        if payment == wallet.payments.first { Text("Not known whether paid") }
      }
    }
  }

  private var limit: some View {
    Section {
      Picker(
        "Ask again above",
        selection: Binding(get: { wallet.limit }, set: { limitIsNotSaved = !wallet.setLimit($0) })
      ) {
        ForEach(Self.limits, id: \.self) { limit in
          Text(verbatim: limit == 0 ? String(localized: "Always ask") : ZapText.sats(limit)).tag(limit)
        }
      }
      .accessibilityIdentifier("zaps.limit")
      if limitIsNotSaved {
        Label("The settings could not be saved.", systemImage: "xmark.octagon")
          .foregroundStyle(.red)
          .accessibilityElement(children: .combine)
      }
    } footer: {
      Text("Every zap needs a tap on Zap. One above this limit is asked about once more.")
    }
  }
}

/// How much, to whom and when.
private struct OpenPaymentHead: View {
  let payment: ZapPayment
  let writer: AccountWriter
  @State private var name: String?

  private func paid(to name: String) -> String {
    String(localized: "\(ZapText.sats(payment.satoshis)) to \(name)", comment: "An amount, and who a payment goes to")
  }

  var body: some View {
    HStack(alignment: .firstTextBaseline) {
      Text(verbatim: name.map(paid(to:)) ?? ZapText.sats(payment.satoshis))
        .font(.headline)
      Spacer(minLength: 8)
      HomeRowTime(createdAt: payment.startedAt)
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("zaps.payment")
    .task(id: payment.id) {
      guard let recipient = payment.recipient else { return }
      name = await writer.zapPerson(ZapSubject(person: recipient, post: nil)).name(of: recipient)
    }
  }
}

private struct ConnectedWalletSection: View {
  let wallet: WalletModel
  let connected: WalletModel.Connected
  @State private var asksToDisconnect = false
  @State private var problem: String?

  var body: some View {
    Section {
      LabeledContent("Wallet") { Text(verbatim: connected.name ?? String(localized: "Connected")) }
        .accessibilityIdentifier("zaps.wallet")
      ForEach(connected.relays, id: \.self) { relay in
        LabeledContent("Relay") { Text(verbatim: relay.shownHost) }
          .accessibilityIdentifier("zaps.relay")
      }
      Button("Disconnect", role: .destructive) { asksToDisconnect = true }
        .accessibilityIdentifier("zaps.disconnect")
        .confirmationDialog("Disconnect the wallet?", isPresented: $asksToDisconnect, titleVisibility: .visible) {
          Button("Disconnect", role: .destructive) { disconnect() }
        } message: {
          Text(message)
        }
      if let problem {
        Label(problem, systemImage: "xmark.octagon")
          .foregroundStyle(.red)
          .accessibilityElement(children: .combine)
      }
    } header: {
      Text("Wallet")
    } footer: {
      Text(
        """
        Its connection is kept in this device's Keychain and never shown. How much this app may spend in all is set \
        in the wallet.
        """)
    }
  }

  private var message: String {
    let common = String(
      localized: "The connection is deleted from this device. Your wallet is not told: remove Astrenza there too.")
    guard !wallet.payments.isEmpty else { return common }
    return Sentences.joined(
      common,
      String(
        localized: """
          It is not known yet whether every payment was made. Once disconnected, Astrenza cannot find out.
          """))
  }

  private func disconnect() {
    do {
      try wallet.disconnect()
      problem = nil
    } catch {
      problem = String(
        localized: "The connection could not be removed from this device's Keychain. Unlock the device and try again.")
    }
  }
}

private struct ConnectWalletSection: View {
  let wallet: WalletModel
  /// Emptied by every try, so no secret stays behind in the field.
  @State private var entry = ""
  @State private var problem: String?
  @State private var isConnecting = false

  var body: some View {
    Section {
      SecureField("nostr+walletconnect://", text: $entry)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .keyboardType(.asciiCapable)
        .submitLabel(.done)
        .onSubmit(connect)
        .holdsWriting(!entry.isEmpty || isConnecting)
        .privacySensitive()
        .accessibilityLabel("Wallet address")
        .accessibilityIdentifier("zaps.address")
      Button(action: connect) {
        HStack(spacing: 10) {
          Text(isConnecting ? "Asking the wallet…" : "Connect")
          if isConnecting { ProgressView() }
        }
      }
      .disabled(entry.isEmpty || isConnecting)
      .accessibilityIdentifier("zaps.connect")
      if let problem {
        Label(problem, systemImage: "xmark.octagon")
          .foregroundStyle(.red)
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("zaps.problem")
      }
    } header: {
      Text("Wallet")
    } footer: {
      Text(
        """
        A wallet with Nostr Wallet Connect gives you an address to paste here. Whoever has it can spend from the \
        wallet: give this app a budget there. Without a wallet, an invoice opens in a wallet app instead.
        """)
    }
    .onChange(of: entry) { if !entry.isEmpty { problem = nil } }
  }

  private func connect() {
    guard !entry.isEmpty, !isConnecting else { return }
    let address = entry
    entry = ""
    isConnecting = true
    Task {
      problem = await wallet.connect(address)
      isConnecting = false
    }
  }
}
