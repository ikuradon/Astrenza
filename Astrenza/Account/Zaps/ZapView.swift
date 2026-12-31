import Compose
import HomeTimeline
import SwiftUI
import TimelineSources
import ZapCore

/// The zap sheet (docs/spec.md, "Zaps"): whom, how much and with which words, and what became of it.
struct ZapView: View {
  @State private var model: ZapModel
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.dynamicTypeSize) private var typeSize

  init(writer: AccountWriter, subject: ZapSubject) {
    _model = State(initialValue: ZapModel(writer: writer, subject: subject))
  }

  var body: some View {
    NavigationStack {
      Form {
        Section { ZapPersonRow(model: model) }
        parts
      }
      .contentMargins(.top, 8, for: .scrollContent)
      .listSectionSpacing(.compact)
      .scrollDismissesKeyboard(.interactively)
      .safeAreaBar(edge: .bottom) { ZapButton(model: model) }
      .signerInset(model.writer.remote)
      .navigationTitle("Zap")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(isOver ? "Close" : "Cancel") { model.close() }.accessibilityIdentifier("zap.close")
        }
      }
    }
    // High enough for the whole form, which half a screen is not; a very large text needs all there is.
    .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.fraction(0.7), .large])
    .interactiveDismissDisabled(model.stage == .making)
    .holdsWriting(isUnderWay)
    .task { await model.open() }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active { Task { await model.checkInvoice() } }
    }
    .onChange(of: model.problem) { _, problem in
      if let problem { AccessibilityNotification.Announcement("\(problem.title)\n\(problem.message)").post() }
    }
    .alert(
      model.asking.map { Text("Zap \(ZapText.sats($0.satoshis)) to \(model.name)?") } ?? Text(verbatim: ""),
      isPresented: Binding(get: { model.asking != nil }, set: { if !$0 { model.asking = nil } }),
      presenting: model.asking
    ) { order in
      Button("Zap \(ZapText.sats(order.satoshis))") { model.confirm(order) }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text("This is more than \(ZapText.sats(model.writer.wallet.limit)), your limit for one zap.")
    }
  }

  /// Something was typed, or it goes on to the payment.
  private var isUnderWay: Bool {
    switch model.stage {
    case .form: !model.typed.isEmpty || !model.comment.isEmpty
    case .making, .paying, .invoice: true
    case .looking, .noAddress, .ended: false
    }
  }

  /// Cancelling does nothing any more.
  private var isOver: Bool {
    switch model.stage {
    case .paying, .ended: true
    case .looking, .noAddress, .form, .making, .invoice: false
    }
  }

  @ViewBuilder private var parts: some View {
    switch model.stage {
    case .looking:
      Section {
        HStack(spacing: 10) {
          ProgressView()
          Text("Asking where \(model.name) takes zaps…").foregroundStyle(.secondary)
        }
      }
    case .noAddress:
      Section {
        Label(
          model.missingAddress(ownRelaysOnly: ResolverDisplay.shared.ownRelaysOnly), systemImage: "bolt.slash"
        )
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("zap.noAddress")
      }
    case .form, .making, .paying: ZapForm(model: model)
    case .invoice(let invoice): ZapInvoiceSections(model: model, invoice: invoice)
    case .ended: ZapEndSections(model: model)
    }
  }
}

/// Who gets it: their picture, their name, and the address the money goes to.
private struct ZapPersonRow: View {
  let model: ZapModel
  @ScaledMetric(relativeTo: .body) private var size = 40.0

  var body: some View {
    let stored = model.person.profile
    // While it is asked for, it may still come.
    let isKnown = stored != nil || model.stage != .looking
    HStack(spacing: 12) {
      SheetAvatar(
        author: model.subject.person,
        profile: isKnown ? HomeProfile(name: stored?.shownName, picture: stored?.picture) : nil, size: size)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: model.name).font(.headline).lineLimit(2)
        if let address = model.person.address {
          Text(verbatim: address.text).font(.subheadline).foregroundStyle(.secondary)
            .accessibilityIdentifier("zap.address")
        }
      }
    }
    .accessibilityElement(children: .combine)
  }
}

/// The amounts to choose from, the field for another one, and the comment.
private struct ZapForm: View {
  @Bindable var model: ZapModel
  @ScaledMetric(relativeTo: .body) private var width = 88.0

  var body: some View {
    Group {
      if let problem = model.problem {
        Section {
          VStack(alignment: .leading, spacing: 4) {
            Label(problem.title, systemImage: "exclamationmark.triangle").font(.headline)
            Text(problem.message).font(.subheadline)
          }
          .foregroundStyle(.red)
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("zap.problem")
          if model.isServerMissing {
            Button("Try again") { Task { await model.askServer() } }.accessibilityIdentifier("zap.askAgain")
          }
        }
      }
      if !model.isServerMissing {
        Section {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: width))], spacing: 10) {
            ForEach(ZapModel.amounts, id: \.self) { ZapAmountButton(model: model, amount: $0) }
          }
          .padding(.vertical, 4)
          TextField("Another amount", text: $model.typed)
            .keyboardType(.numberPad)
            .accessibilityIdentifier("zap.amount")
        } header: {
          Text("Sats")
        } footer: {
          if let hint = model.hint { Text(verbatim: hint).foregroundStyle(.red).accessibilityIdentifier("zap.hint") }
        }
        Section {
          TextField("Comment", text: $model.comment, axis: .vertical)
            .lineLimit(1...4)
            .accessibilityIdentifier("zap.comment")
        } footer: {
          Text(footer)
        }
      }
    }
    .disabled(model.stage != .form)
  }

  private var footer: LocalizedStringKey {
    model.writer.wallet.connected == nil
      ? "Zaps are public: who, whom, how much and the comment. No wallet is connected, so the invoice opens in a wallet app. One can be connected in Settings, under Wallet and zaps on the account's page."
      : "Zaps are public: who, whom, how much and the comment."
  }
}

private struct ZapAmountButton: View {
  let model: ZapModel
  let amount: Int64

  var body: some View {
    let isChosen = model.typed.isEmpty && model.chosen == amount
    Button {
      (model.chosen, model.typed) = (amount, "")
    } label: {
      Text(amount, format: .number).frame(maxWidth: .infinity)
    }
    .buttonStyle(.bordered)
    .tint(isChosen ? .orange : .secondary)
    .overlay { if isChosen { Capsule().stroke(.orange, lineWidth: 2) } }
    .buttonBorderShape(.capsule)
    .disabled(!model.takes(amount))
    .accessibilityLabel(ZapText.sats(amount))
    .accessibilityAddTraits(isChosen ? .isSelected : [])
    .accessibilityIdentifier("zap.amount.\(amount)")
  }
}

/// Zap, with the amount and the person on it: nothing is paid without a tap here. In its place, what is being done.
private struct ZapButton: View {
  let model: ZapModel

  var body: some View {
    switch model.stage {
    case .form where !model.isServerMissing:
      Button {
        model.zap()
      } label: {
        Text("Zap \(model.satoshis.map(ZapText.sats) ?? "") to \(model.name)")
          .lineLimit(2)
          .frame(maxWidth: .infinity, minHeight: 32)
      }
      .buttonStyle(.glassProminent)
      .tint(.orange)
      .disabled(!model.canZap)
      .padding(.horizontal, 16)
      .padding(.bottom, 8)
      .accessibilityIdentifier("zap.send")
    case .making: busy("Getting an invoice. Nothing is paid yet.")
    case .paying: busy("Your wallet is paying. This can take a minute.")
    default: EmptyView()
    }
  }

  private func busy(_ text: LocalizedStringKey) -> some View {
    HStack(spacing: 10) {
      ProgressView()
      Text(text).font(.callout)
    }
    .bottomBannerStyle()
    .padding(.horizontal, 16)
    .padding(.bottom, 8)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("zap.busy")
  }
}
