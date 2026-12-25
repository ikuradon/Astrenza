import RelayCore
import Store
import SwiftUI

/// One relay of the page "Data use": how much came from it, and how much of that was new.
struct DataUseRelayRow: View {
  let relay: DataUseSummary.Relay
  @ScaledMetric private var height: CGFloat = 4

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: relay.relay.shownAddress).fixedSize(horizontal: false, vertical: true)
      Group {
        if let new = relay.new {
          Text("\(relay.count.events) events, \(Self.percent(new)) new")
        } else {
          Text("No events")
        }
        Text("\(StorageView.size(relay.count.down)) received, \(StorageView.size(relay.count.up)) sent")
      }
      .font(.footnote)
      .foregroundStyle(.secondary)
      // How much of all relays it is.
      GeometryReader { proxy in
        Capsule().fill(DataUsePart.relays.color).frame(width: max(height, proxy.size.width * relay.share))
      }
      .frame(height: height)
      .background(Color(uiColor: .tertiarySystemFill), in: .capsule)
      .accessibilityHidden(true)
      .padding(.top, 2)
    }
    .padding(.vertical, 2)
    .accessibilityElement(children: .combine)
  }

  /// Hardly any is not none.
  static func percent(_ part: Double) -> String {
    let percent = FloatingPointFormatStyle<Double>.Percent.percent
    return part.formatted(
      part > 0 && part < 0.01 ? percent.precision(.significantDigits(1)) : percent.precision(.fractionLength(0)))
  }
}

/// What was counted of one relay in the period picked.
struct DataUseRelayView: View {
  let relay: DataUseSummary.Relay
  let period: DataUsePeriod

  var body: some View {
    let count = relay.count
    Form {
      Section {
        Text(verbatim: relay.relay.shownAddress).textSelection(.enabled)
      }
      Section {
        LabeledContent("Events") { Text(count.events.formatted()) }
        LabeledContent("New to this device") { Text(verbatim: new) }
          .accessibilityIdentifier("dataUse.relay.new")
        LabeledContent(
          String(localized: "dataUse.received", defaultValue: "Received", comment: "Data use of a relay: how much came")
        ) {
          Text(verbatim: StorageView.size(count.down))
        }
        LabeledContent(
          String(localized: "dataUse.sent", defaultValue: "Sent", comment: "Data use of a relay: how much went out")
        ) {
          Text(verbatim: StorageView.size(count.up))
        }
        LabeledContent("On mobile data") { Text(verbatim: StorageView.size(relay.amount.mobile)) }
      } header: {
        period == .today ? Text("Today") : Text("This month")
      }
      let purposes = RelayPurposes.named.filter { count.purposes.contains($0.purpose) }
      if !purposes.isEmpty {
        Section("What it is used for") {
          ForEach(purposes, id: \.purpose.rawValue) { Text($0.title) }
        }
      }
      Section {
        LabeledContent(
          String(
            localized: "dataUse.opened", defaultValue: "Opened",
            comment: "Data use of a relay, under Connections: how many times one was made")
        ) {
          Text(count.connections.formatted())
        }
        LabeledContent("Failed or lost") { Text(count.failures.formatted()) }
      } header: {
        Text("Connections")
      } footer: {
        if let since = relay.since?.shown { Text("Counted since \(since).") }
      }
    }
    .navigationTitle("Relay")
    .navigationBarTitleDisplayMode(.inline)
  }

  /// How many events were new, and which part of all.
  private var new: String {
    let count = relay.count.newEvents.formatted()
    guard let part = relay.new else { return count }
    return String(
      localized: "\(count) (\(DataUseRelayRow.percent(part)))",
      comment: "Data use of a relay: how many events were new, and which part of all, as in 1,107 (9%)")
  }
}

extension RelayPurposes {
  fileprivate static var named: [(purpose: RelayPurposes, title: LocalizedStringKey)] {
    [
      (.own, "One of your relays"), (.people, "Posts of and to other people"), (.lookups, "Profiles and lists"),
      (.messages, "Messages"), (.search, "Search"), (.signer, "Remote signer"), (.wallet, "Wallet"),
    ]
  }
}
