import SwiftUI
import UIKit
import ZapCore

/// The invoice in the sheet of an account without a wallet: another app pays it.
struct ZapInvoiceSections: View {
  let model: ZapModel
  let invoice: ZapInvoice
  @Environment(\.openURL) private var openURL
  @State private var isCopied = false
  @State private var opensNothing = false

  var body: some View {
    Section {
      if let order = model.order { LabeledContent("Amount") { Text(verbatim: ZapText.sats(order.satoshis)) } }
      LabeledContent("Can be paid until") {
        Text(Date(timeIntervalSince1970: TimeInterval(invoice.bolt11.expiresAt)), format: .dateTime.hour().minute())
      }
    } footer: {
      Text("Astrenza has checked this invoice: it asks for this amount and was made for this zap. It can be paid once.")
    }
    Section {
      Button("Open in a wallet app", systemImage: "arrow.up.forward.app") {
        guard let link = URL(string: "lightning:\(invoice.bolt11.text)") else { return }
        openURL(link) { opensNothing = !$0 }
      }
      .accessibilityIdentifier("zap.openWallet")
      if opensNothing {
        Label(
          "No app on this device opens invoices. Copy it and paste it into your wallet.",
          systemImage: "exclamationmark.triangle"
        )
        .foregroundStyle(.red)
        .accessibilityIdentifier("zap.opensNothing")
      }
      Button(isCopied ? "Copied" : "Copy the invoice", systemImage: isCopied ? "checkmark" : "doc.on.doc") {
        UIPasteboard.general.string = invoice.bolt11.text
        isCopied = true
      }
      .accessibilityIdentifier("zap.copyInvoice")
    }
  }
}

/// How a zap ended, as far as it is known.
struct ZapEndSections: View {
  let model: ZapModel

  var body: some View {
    switch model.end {
    case .paid:
      Section {
        Label(sent, systemImage: "checkmark.circle.fill")
          .font(.headline)
          .foregroundStyle(.green)
          .accessibilityIdentifier("zap.paid")
      } footer: {
        Text("The server of the address writes a receipt, which everybody can read.")
      }
    case .notPaid(let problem):
      Section {
        Label(problem.title, systemImage: "xmark.circle").font(.headline)
          .accessibilityIdentifier("zap.notPaid")
        Text(verbatim: problem.message).font(.subheadline)
        Button("Zap again") { Task { await model.startAgain() } }.accessibilityIdentifier("zap.again")
      }
    case .failed(let reason):
      Section {
        Label(ZapNews.saidFailed, systemImage: "exclamationmark.triangle").font(.headline)
          .accessibilityIdentifier("zap.failed")
        Text(verbatim: reason.message).font(.subheadline)
        Text(verbatim: ZapNews.lookFirst).font(.subheadline)
        Button("Zap again") { Task { await model.startAgain() } }.accessibilityIdentifier("zap.again")
      }
    case .unknown(let payment):
      Section {
        OpenPaymentRows(payment: payment, wallet: model.writer.wallet) { Task { await model.startAgain() } }
      } header: {
        Text("Asked to pay \(ZapText.sats(payment.satoshis))")
      } footer: {
        Text("Astrenza asked once, and does not pay this a second time.")
      }
    case nil: EmptyView()
    }
  }

  private var sent: String {
    guard let order = model.order else { return String(localized: "The zap was paid") }
    return String(localized: "\(ZapText.sats(order.satoshis)) sent to \(model.name)")
  }
}

/// A payment whose end is not known, in the zap sheet and in the settings: what was heard of it, and what can be done.
struct OpenPaymentRows: View {
  let payment: ZapPayment
  let wallet: WalletModel
  /// Told when the user took it off the list.
  var removed: () -> Void = {}
  @State private var asksToRemove = false

  private var isUnderWay: Bool { wallet.underWay.contains(payment.id) }
  private var isBusy: Bool { isUnderWay || wallet.checking.contains(payment.id) }

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      if isBusy { ProgressView() } else { Image(systemName: "questionmark.circle").foregroundStyle(.orange) }
      Text(verbatim: said)
    }
    .font(.subheadline)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("zap.unknown")
    Button("Ask the wallet again") { Task { await wallet.check(payment) } }
      .disabled(isBusy)
      .accessibilityIdentifier("zap.lookUp")
    Button("Stop asking about it", role: .destructive) { asksToRemove = true }
      .disabled(isBusy)
      .accessibilityIdentifier("zap.forget")
      .confirmationDialog("Stop asking about this payment?", isPresented: $asksToRemove, titleVisibility: .visible) {
        Button("Stop asking", role: .destructive) {
          wallet.forget(payment)
          removed()
        }
      } message: {
        Text("Look in your wallet first. If this was paid, zapping again pays again.")
      }
  }

  private var said: String {
    if isUnderWay { return String(localized: "Your wallet is paying. This can take a minute.") }
    return switch wallet.words[payment.id] {
    case .onItsWay: String(localized: "Your wallet says that the payment is on its way.")
    case .unknownToWallet:
      String(
        localized: """
          Your wallet does not know this payment. That may mean that it was never made, but not every wallet can tell.
          """)
    case .noAnswer(let reason):
      Sentences.joined(String(localized: "It is not known whether this was paid."), reason.message)
    case .otherWallet:
      String(localized: "The wallet that was asked is not connected any more. Only it knows whether this was paid.")
    case nil: String(localized: "It is not known whether this was paid.")
    }
  }
}
