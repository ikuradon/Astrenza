import AlertCore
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
      await app.alerts.readState()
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
      }
      .id(Self.top)
      if let document, let offer = push.offer(at: place) {
        let isFirst = isOn || offer.obstacle != nil
        if isFirst { PushActionSection(place: place, offer: offer, app: app) }
        PushWatchedSection(offer: offer)
        PushKindsSection(offer: offer)
        PushLearnsSection(place: place, document: document, offer: offer, app: app)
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
      .foregroundStyle(.secondary)
    case .silent, .unreadable:
      Label(page?.trouble ?? "", systemImage: "exclamationmark.triangle")
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("push.trouble")
      Button("Ask again") { Task { await push.read(place.server) } }.accessibilityIdentifier("push.ask")
    }
  }
}

// MARK: - On and off

private struct PushActionSection: View {
  let place: PushServers.Place
  let offer: PushOffer
  let app: AppModel

  private var push: PushServers { app.alerts.push }
  private var registration: PushRegistration? { push.registration(at: place) }

  var body: some View {
    Section {
      if let registration { PushStateRow(registration: registration) }
      if let run = push.runs[place], run.machine.phase != .idle {
        PushRunRows(place: place, run: run, push: push, isChange: registration != nil)
      } else if let obstacle = offer.obstacle {
        Label(obstacle.line, systemImage: "exclamationmark.triangle")
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("push.obstacle")
      } else if registration == nil || push.isUnsaved(place) {
        begin
      }
      if registration != nil { PushOffButton(place: place, push: push) }
    } footer: {
      if let footer { Text(verbatim: footer).accessibilityIdentifier("push.footer") }
    }
  }

  @ViewBuilder private var begin: some View {
    switch app.pushSigning(of: place.account) {
    case .signs:
      if registration != nil {
        Button("Save") { Task { await push.save(place) } }.accessibilityIdentifier("push.save")
      } else {
        Button("Turn on") { Task { await push.turnOn(place) } }
          .disabled(push.isPhoneBusy)
          .accessibilityIdentifier("push.turnOn")
      }
    case .never:
      Text(
        """
        This account is read-only, and a push server wants its signature. Add its private key or connect a signer to \
        use one.
        """
      )
      .accessibilityIdentifier("push.readOnly")
    case .whenShown:
      Text("This account signs with a remote signer. Switch to this account first, then come back here.")
        .accessibilityIdentifier("push.otherAccount")
    }
  }

  private var footer: String? {
    if push.notEnded.contains(place) {
      return String(localized: "The server did not confirm that it was turned off, so it may go on. Try again later.")
    }
    if registration != nil {
      // What it was told holds until it hears otherwise.
      guard push.isUnsaved(place) else { return nil }
      return offer.obstacle == nil
        ? String(localized: "The server does not know yet what you changed. Your account signs the change.")
        : String(localized: "It still sends what you chose before, until you turn it off.")
    }
    guard offer.obstacle == nil, push.runs[place] == nil, app.pushSigning(of: place.account) == .signs else {
      return nil
    }
    return push.isPhoneBusy
      ? String(localized: "Another server is being turned on. One at a time.")
      : String(localized: "Your account signs once. You can turn it off here at any time.")
  }
}

private struct PushStateRow: View {
  let registration: PushRegistration

  var body: some View {
    let isOn = registration.status == .active
    Label(words, systemImage: isOn ? "checkmark.circle.fill" : "exclamationmark.triangle")
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("push.state")
  }

  private var words: LocalizedStringResource {
    switch registration.status {
    case .active: "This server is on"
    case .waiting: "The server’s first push did not arrive yet"
    case .gone: "Its pushes do not reach this iPhone any more"
    }
  }
}

/// A registration on its way or stopped on it: which step, and what can be done.
private struct PushRunRows: View {
  let place: PushServers.Place
  let run: PushServers.Run
  let push: PushServers
  let isChange: Bool

  var body: some View {
    switch run.machine.phase {
    case .working(let step):
      HStack(spacing: 10) {
        Text(step.now)
        Spacer(minLength: 0)
        ProgressView()
      }
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("push.step")
      if run.isLate {
        Text(
          """
          Nothing came yet. iOS may hold a silent push back, above all in Low Power Mode. Keep waiting, or stop and try \
          again later.
          """
        )
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("push.late")
      }
      // Once the server was told, only its answer says whether it is on.
      if step != .registration {
        Button("Stop", role: .cancel) { push.stop(place) }.accessibilityIdentifier("push.stop")
      }
    case .failed(let step, let problem):
      Label(problem.line(at: step, unsigned: run.unsigned), systemImage: "xmark.octagon")
        .foregroundStyle(.red)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("push.failed")
      Button("Try again") { Task { if isChange { await push.save(place) } else { await push.turnOn(place) } } }
        .disabled(!isChange && push.isPhoneBusy)
        .accessibilityIdentifier("push.again")
    case .idle, .done: EmptyView()
    }
  }
}

private struct PushOffButton: View {
  let place: PushServers.Place
  let push: PushServers

  var body: some View {
    Button(role: .destructive) {
      Task { await push.turnOff(place) }
    } label: {
      HStack(spacing: 10) {
        Text("Turn off")
        if push.ending.contains(place) { ProgressView() }
      }
    }
    .disabled(push.ending.contains(place))
    .accessibilityIdentifier("push.turnOff")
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
        Label(relay.shownHost, systemImage: "minus").foregroundStyle(.secondary).accessibilityIdentifier(
          "push.unwatched")
      }
      if offer.watched.isEmpty {
        Text("It stands beside none of the relays you read, so little or nothing may come from it.")
          .accessibilityIdentifier("push.noRelay")
      }
    } header: {
      Text("Relays it watches")
    } footer: {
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
      } footer: {
        VStack(alignment: .leading, spacing: 8) {
          if !offer.missing.isEmpty {
            Text("Astrenza looks these up itself: \(Self.names(offer.missing)).").accessibilityIdentifier(
              "push.missing")
          }
          if offer.offersMessages {
            Text("It could announce direct messages too. Astrenza does not ask it to.")
          }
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
    } footer: {
      if let build = push.build { Text(verbatim: bridge(build)).accessibilityIdentifier("push.bridge") }
    }
  }

  private func bridge(_ build: PushBuild) -> String {
    let isOneHand = build.hasOneOperator && build.suggested == place.server
    return Sentences.joined(
      String(
        localized: """
          Its pushes reach Apple through \(build.bridge.name), a bridge. That one sees when a push comes for this \
          iPhone, not what is in it.
          """),
      offer.tellsBridge ? String(localized: "From this server it also learns which account you use.") : "",
      isOneHand
        ? String(localized: "The same operator runs the server and the bridge, and could put both together.") : "")
  }
}
