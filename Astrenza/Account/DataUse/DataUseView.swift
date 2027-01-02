import AstrenzaDesign
import RelayCore
import Store
import SwiftUI
import TimelineSources

/// How much went over the network, for what, and through which relay (docs/spec.md, "Data use").
struct DataUseView: View {
  @Bindable var model: DataUseModel
  @State private var asksForReset = false
  /// Coming back from a relay is no opening.
  @State private var isOpen = false

  var body: some View {
    Form {
      Section {
        Picker("Period", selection: $model.period) {
          Text("Today").tag(DataUsePeriod.today)
          Text("This month").tag(DataUsePeriod.month)
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("dataUse.period")
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
      }
      if LowPower.shared.isOn {
        Section {
          Label(
            "Low Power Mode is on: fewer relays are read, and new replies to an open post are asked for only at a pull.",
            systemImage: "battery.25percent"
          )
          .accessibilityIdentifier("dataUse.lowPower")
        }
      }
      if let summary = model.summary {
        totalSection(summary)
        MeasuredUseSection(days: model.measured)
        relaysSection(summary)
        resetSection(summary)
      } else if model.isUnreadable {
        Section {
          Text("What was counted could not be read. A reset starts anew.")
          resetButton
        }
      }
    }
    .overlay { if model.summary == nil, !model.isUnreadable { LoadingNote("Adding up…") } }
    .navigationTitle("Data use")
    .navigationBarTitleDisplayMode(.inline)
    .onAppear {
      if !isOpen { model.open() }
      isOpen = true
    }
    .task(id: model.period) { await model.read() }
    .refreshesOnPull {
      // No relay is asked: it is there at once.
      async let least: Void = PullHost.sleep(PullRule.Times.least)
      await model.read()
      await least
    }
    .alert("Reset data use?", isPresented: $asksForReset) {
      Button("Reset", role: .destructive) { Task { await model.reset() } }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("What was counted so far is deleted from this device.")
    }
  }

  private func totalSection(_ summary: DataUseSummary) -> some View {
    Section {
      VStack(alignment: .leading, spacing: 10) {
        let size = StorageView.size(summary.total.all)
        Text(verbatim: size).font(.role(.total))
          .accessibilityLabel(Text("\(size) in all"))
          .accessibilityIdentifier("dataUse.total")
        PartsBar(parts: summary.parts.map { ($0.part.color, $0.amount.all) })
      }
      .padding(.vertical, 4)
      ForEach(summary.parts, id: \.part) { part, amount in
        PartRow(
          color: part.color, title: Text(part.title),
          note: amount.mobile > 0 ? Text("\(StorageView.size(amount.mobile)) on mobile data") : nil,
          value: Text(verbatim: StorageView.size(amount.all))
        )
        .accessibilityIdentifier("dataUse.part")
      }
      LabeledContent("Wi-Fi") { Text(verbatim: StorageView.size(summary.total.wifi)) }
      LabeledContent("On mobile data") { Text(verbatim: StorageView.size(summary.total.mobile)) }
        .accessibilityIdentifier("dataUse.mobile")
    } note: {
      Text(
        """
        Sizes are about right, not exact: what a relay compresses on the way is estimated from how small its first \
        messages get.
        """)
    }
  }

  private func relaysSection(_ summary: DataUseSummary) -> some View {
    Section {
      if summary.relays.isEmpty { EmptyLine(Text("No relays yet")) }
      ForEach(summary.relays) { relay in
        NavigationLink {
          DataUseRelayView(relay: relay, period: summary.period)
        } label: {
          DataUseRelayRow(relay: relay)
        }
        .accessibilityIdentifier("dataUse.relay")
      }
    } header: {
      Text("Relays")
    } note: {
      if !summary.relays.isEmpty {
        Text(
          """
          New is what this device did not have yet. A relay that sends a lot and little of it new brings what others \
          bring too.
          """)
      }
    }
  }

  private func resetSection(_ summary: DataUseSummary) -> some View {
    Section {
      resetButton.disabled(summary.since == nil)
    } note: {
      if let since = summary.since?.shown {
        Text(
          """
          All accounts together, counted since \(since). It stays on this device, and days older than 13 months are \
          deleted.
          """)
      }
    }
  }

  private var resetButton: some View {
    Button("Reset", role: .destructive) { asksForReset = true }
      .accessibilityIdentifier("dataUse.reset")
  }
}

extension DataUsePart {
  fileprivate var title: LocalizedStringKey {
    switch self {
    case .relays: "Relays"
    case .pictures: "Pictures and link pages"
    case .videos: "Videos"
    case .previewServer: "Preview server"
    case .pushServers: "Push servers"
    case .addresses: "NIP-05 and lightning addresses"
    }
  }

  var color: Color {
    switch self {
    case .relays: PartColor.violet
    case .pictures: PartColor.green
    case .videos: PartColor.orange
    case .previewServer: PartColor.pink
    case .pushServers: PartColor.blue
    case .addresses: PartColor.gray
    }
  }
}

extension DataUseDay {
  var shown: String? { date()?.formatted(date: .abbreviated, time: .omitted) }
}
