import AlertCore
import AstrenzaDesign
import NostrKit
import PushCore
import RelayCore
import SwiftUI

/// One push server for one account (docs/spec.md, "Notifications"): what it would do and what it learns, all before
/// anything is signed, then its state and the way out.
struct PushServerView: View {
  let place: PushServers.Place
  let app: AppModel

  private var push: PushServers { app.alerts.push }
  private var document: PushServerDocument? { push.document(of: place.server) }
  private var isOn: Bool { push.registration(at: place) != nil }
  private static let top = "top"

  var body: some View {
    ScrollViewReader { scroll in
      // What it does and learns stands before the button that turns it on. First stands that it is on, or cannot be.
      form.onChange(of: isOn) { withAnimation { scroll.scrollTo(Self.top, anchor: .top) } }
    }
    .navigationTitle(Text(verbatim: push.name(of: place.server)))
    .navigationBarTitleDisplayMode(.inline)
    .task {
      app.alerts.readChoices()
      if push.readRelays[place.account] == nil { await push.look(for: place.account) }
      await push.read(place.server)
    }
  }

  private var form: some View {
    Form {
      Section {
        LabeledContent("Address") { Text(verbatim: place.server.name) }
        if let contact = document?.contact {
          LabeledContent("Run by") { Text(verbatim: contact) }.accessibilityIdentifier("push.contact")
        }
        PushPageRow(place: place, push: push)
        PushEndingRow(server: place.server, push: push)
      }
      .id(Self.top)
      if let document, let offer = push.offer(at: place) {
        // Where a yes is all it waits for, the switches for that come before the button, and stay in their place.
        let isFirst = isOn || offer.obstacle != nil && !offer.needsYes
        if isFirst { PushActionSection(place: place, offer: offer, app: app) }
        // What needs its own yes stands by the button that tells the server of it.
        if isOn { PushConsentSections(place: place, offer: offer, app: app) }
        PushWatchedSection(offer: offer)
        PushKindsSection(offer: offer)
        PushLearnsSection(place: place, document: document, offer: offer, app: app)
        if !isFirst { PushConsentSections(place: place, offer: offer, app: app) }
        if !isFirst { PushActionSection(place: place, offer: offer, app: app) }
      } else if isOn {
        Section { PushOffButton(place: place, push: push) }
      }
    }
  }
}

/// What the server answered, when that is no use.
private struct PushPageRow: View {
  let place: PushServers.Place
  let push: PushServers

  var body: some View {
    let page = push.pages[place.server]
    switch page {
    case .read: EmptyView()
    case .asking, nil:
      HStack(spacing: 10) {
        Text("Asking the server…")
        ProgressView()
      }
      .foregroundStyle(.textSecondary)
    case .silent, .unreadable:
      Label(page?.trouble ?? "", systemImage: "exclamationmark.triangle")
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("push.trouble")
      Button("Ask again") { Task { await push.read(place.server) } }.accessibilityIdentifier("push.ask")
    }
  }
}

// MARK: - What it does and learns

private struct PushWatchedSection: View {
  let offer: PushOffer

  var body: some View {
    Section {
      ForEach(offer.watched, id: \.self) { relay in
        Label(relay.shownHost, systemImage: "checkmark").accessibilityIdentifier("push.watched")
      }
      ForEach(offer.unwatched, id: \.self) { relay in
        Label(relay.shownHost, systemImage: "minus").foregroundStyle(.textSecondary)
          .accessibilityIdentifier("push.unwatched")
      }
      if offer.watched.isEmpty {
        Text("It stands beside none of the relays you read, so little or nothing may come from it.")
          .accessibilityIdentifier("push.noRelay")
      }
    } header: {
      Text("Relays it watches")
    } note: {
      if !offer.unwatched.isEmpty {
        Text("Those with a line are not watched: Astrenza looks there itself when iOS wakes it.")
      }
    }
  }
}

private struct PushKindsSection: View {
  let offer: PushOffer

  private static let order: [AlertKind] = [.reply, .mention, .quote, .zap, .repost, .reaction, .message, .post]

  var body: some View {
    if !offer.kinds.isEmpty || !offer.missing.isEmpty {
      Section {
        if !offer.kinds.isEmpty {
          Text(verbatim: Self.names(offer.kinds)).accessibilityIdentifier("push.kinds")
        }
      } header: {
        Text("What it tells you of")
      } note: {
        if !offer.missing.isEmpty {
          Text("Astrenza looks these up itself: \(Self.names(offer.missing)).").accessibilityIdentifier("push.missing")
        }
      }
    }
  }

  private static func names(_ kinds: Set<AlertKind>) -> String {
    order.filter(kinds.contains).map { String(localized: $0.name) }.formatted(.list(type: .and, width: .narrow))
  }
}

/// Everything whoever runs the server comes to know, and the bridge.
private struct PushLearnsSection: View {
  let place: PushServers.Place
  let document: PushServerDocument
  let offer: PushOffer
  let app: AppModel

  private var push: PushServers { app.alerts.push }

  var body: some View {
    Section {
      Text(
        """
        Which account this is, which relays you read, and whom you follow and mute publicly. It sees who replies to you \
        or reacts, and when, and that it goes to this iPhone.
        """)
      let others = push.others(at: place).map { app.title(of: $0) }
      if !others.isEmpty {
        Text(
          """
          It can tell that this account and \(others.formatted(.list(type: .and, width: .narrow))) are on the same \
          iPhone.
          """
        )
        .accessibilityIdentifier("push.others")
      }
      if offer.signsInAsUser {
        Text("It can sign in to your relays as you, and then reads what they show to you alone.")
          .accessibilityIdentifier("push.signsIn")
      }
      if document.access == .closed {
        Text("It takes only whom its operator lets in.").accessibilityIdentifier("push.closed")
      }
    } header: {
      Text("What whoever runs it learns")
    } note: {
      if let build = push.build { Text(verbatim: bridge(build)).accessibilityIdentifier("push.bridge") }
    }
  }

  private func bridge(_ build: PushBuild) -> String {
    let isOneHand = build.hasOneOperator && build.suggested == place.server
    return Sentences.joined(
      String(
        localized: """
          Its pushes reach Apple through \(build.bridge.name), a bridge. That one sees which push server this iPhone \
          uses and when a push comes, not what is in it.
          """),
      offer.tellsBridge ? String(localized: "From this server it also learns which account you use.") : "",
      isOneHand
        ? String(localized: "The same operator runs the server and the bridge, and could put both together.") : "")
  }
}
