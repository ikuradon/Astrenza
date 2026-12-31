import AlertCore
import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources

/// "Notifications": how they come, and what each account is told of (docs/spec.md, "Notifications").
struct AlertSettingsView: View {
  let app: AppModel

  private var alerts: Alerts { app.alerts }
  private var way: Binding<AlertWay> {
    Binding(get: { alerts.way }, set: { way in Task { await alerts.choose(way) } })
  }

  var body: some View {
    Form {
      Section {
        Picker("Notifications", selection: way) {
          Text("Off").tag(AlertWay.off)
          Text("iOS wakes Astrenza").tag(AlertWay.wake)
        }
        .pickerStyle(.inline)
        .labelsHidden()
      } footer: {
        VStack(alignment: .leading, spacing: 8) {
          Text(
            """
            iOS decides when: sometimes every hour, sometimes a few times a day. Not in Low Power Mode, and not after \
            you close Astrenza in the app switcher. No server is involved.
            """)
          if alerts.way != .off, let look = alerts.lastLook {
            Text("Last look: \(Self.time(look))").accessibilityIdentifier("alerts.lastLook")
          }
        }
      }
      if let trouble = alerts.trouble { TroubleSection(trouble: trouble, alerts: alerts) }
      if alerts.way != .off {
        Section("Accounts") {
          ForEach(app.accounts) { AccountAlertsLink(entry: $0, app: app) }
        }
        Section {
          Button("Send a test notification") { Task { await alerts.sendTest() } }
            .accessibilityIdentifier("alerts.test")
        }
      }
    }
    .navigationTitle("Notifications")
    .navigationBarTitleDisplayMode(.inline)
    .task { await alerts.readState() }
  }

  /// The time alone, when it was today.
  private static func time(_ second: Int64) -> String {
    let date = Date(timeIntervalSince1970: TimeInterval(second))
    let isToday = Calendar.current.isDateInToday(date)
    return date.formatted(date: isToday ? .omitted : .abbreviated, time: .shortened)
  }
}

/// The row that leads there.
struct AlertSettingsLink: View {
  let alerts: Alerts

  var body: some View {
    SettingsLink(.alerts, "Notifications", systemImage: "bell.badge", notice: alerts.trouble?.line) {
      Text(alerts.way == .off ? "Off" : "On").foregroundStyle(.secondary)
    }
  }
}

/// What is wrong, and the way to where it is mended.
private struct TroubleSection: View {
  let trouble: Alerts.Trouble
  let alerts: Alerts
  @Environment(\.openURL) private var openURL

  var body: some View {
    Section {
      SettingsNotice(trouble.line)
      if let page = trouble.page {
        Button("Open iPhone Settings") { if let url = URL(string: page) { openURL(url) } }
          .accessibilityIdentifier("alerts.openSettings")
      } else {
        Button("Allow notifications") { Task { await alerts.allow() } }
          .accessibilityIdentifier("alerts.allow")
      }
    }
  }
}

extension Alerts.Trouble {
  /// In a few words, for a row too.
  var line: String {
    switch self {
    case .notAsked: String(localized: "Notifications are not allowed yet")
    case .notAllowed: String(localized: "iOS does not allow notifications")
    case .noBackgroundRefresh: String(localized: "Background App Refresh is off")
    }
  }

  /// Nil: iOS can be asked here.
  fileprivate var page: String? {
    switch self {
    case .notAsked: nil
    case .notAllowed: UIApplication.openNotificationSettingsURLString
    case .noBackgroundRefresh: UIApplication.openSettingsURLString
    }
  }
}

private struct AccountAlertsLink: View {
  let entry: AccountListEntry
  let app: AppModel
  @ScaledMetric(relativeTo: .body) private var size = 32.0
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    let page = SettingsPage.accountAlerts(entry.account)
    NavigationLink(value: page) {
      HStack(spacing: 8) {
        AccountPicture(entry: entry, pictures: app.pictures, size: size)
        // Beside the value a large name has room for a few letters only.
        let isLarge = dynamicTypeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: entry.title).lineLimit(isLarge ? 2 : 1)
          if isLarge { value }
        }
        Spacer(minLength: 0)
        if !isLarge { value }
      }
    }
    .accessibilityIdentifier(page.identifier)
  }

  private var value: some View {
    Text(app.alerts.choices(of: entry.account).tellsAnything ? "On" : "Off").foregroundStyle(.secondary)
  }
}

/// What one account is told of. All of it counts at once.
struct AccountAlertsView: View {
  let account: PublicKey
  let app: AppModel

  private var choices: AlertChoices { app.alerts.choices(of: account) }

  var body: some View {
    Form {
      Section {
        Toggle("Notify me about this account", isOn: binding(\.isOn)).accessibilityIdentifier("alerts.isOn")
      }
      if choices.isOn {
        Section {
          ForEach(Self.kinds, id: \.kind) { kind, name in
            Toggle(name, isOn: app.alerts.tells(account, of: kind))
              .accessibilityIdentifier("alerts.\(kind.rawValue)")
          }
        } header: {
          Text("Notify me of")
        } footer: {
          Text("Reactions and reposts come without a sound and without lighting up the screen.")
        }
        Section {
          Picker(
            LocalizedStringResource(
              "alerts.from", defaultValue: "From", comment: "Settings: whose replies are told of"),
            selection: binding(\.from)
          ) {
            Text("Everyone").tag(AlertChoices.Source.everyone)
            Text("People I follow").tag(AlertChoices.Source.follows)
          }
          .accessibilityIdentifier("alerts.from")
        } footer: {
          Text(
            """
            People you muted are left out. Somebody muted privately in another app can still come through while the \
            iPhone is locked.
            """)
        }
        MessageAlertsSection(account: account, app: app)
        PostAlertsSection(account: account, alerts: app.alerts)
      }
    }
    .navigationTitle(Text(verbatim: app.title(of: account)))
    .navigationBarTitleDisplayMode(.inline)
    .task { await app.alerts.readState() }
  }

  private static let kinds: [(kind: AlertKind, name: LocalizedStringResource)] = [
    (.reply, "Replies"),
    (
      .mention,
      LocalizedStringResource("alerts.mentions", defaultValue: "Mentions", comment: "Posts that name the account")
    ),
    (.quote, "Quotes"), (.zap, "Zaps"), (.repost, "Reposts"), (.reaction, "Reactions"),
  ]

  private func binding<Value>(_ part: WritableKeyPath<AlertChoices, Value>) -> Binding<Value> {
    Binding(get: { choices[keyPath: part] }, set: { new in app.alerts.change(account) { $0[keyPath: part] = new } })
  }
}

extension Alerts {
  /// A switch for one kind.
  fileprivate func tells(_ account: PublicKey, of kind: AlertKind) -> Binding<Bool> {
    Binding(
      get: { self.choices(of: account).kinds.contains(kind) },
      set: { isOn in
        self.change(account) { if isOn { $0.kinds.insert(kind) } else { $0.kinds.remove(kind) } }
      })
  }
}

/// Direct messages: only a key on this device opens them while the app is away. An account that only reads has none.
private struct MessageAlertsSection: View {
  let account: PublicKey
  let app: AppModel

  var body: some View {
    if let entry = app.accounts.first(where: { $0.account == account }), entry.canWrite {
      Section {
        if entry.signsRemotely {
          VStack(alignment: .leading, spacing: 2) {
            Text("Messages")
            Text("Not possible this way: only your signer can open them.")
              .font(.footnote)
              .foregroundStyle(.secondary)
          }
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("alerts.noMessages")
        } else {
          Toggle("Messages", isOn: app.alerts.tells(account, of: .message)).accessibilityIdentifier("alerts.message")
        }
      } footer: {
        if !entry.signsRemotely {
          Text(
            """
            It only says “New message”, not who wrote it or what. Messages cannot be opened while the iPhone is locked: \
            you are notified after a look while it is unlocked.
            """)
        }
      }
    }
  }
}

/// The people whose new posts the account is told of, each to take off here. They are chosen on their profiles.
private struct PostAlertsSection: View {
  let account: PublicKey
  let alerts: Alerts
  @State private var profiles: [PublicKey: HomeProfile] = [:]
  @ScaledMetric(relativeTo: .body) private var size = 32.0

  private var people: [PublicKey] { alerts.choices(of: account).people }

  var body: some View {
    Section {
      ForEach(people, id: \.self) { person in
        HStack(spacing: 12) {
          SheetAvatar(author: person, profile: profiles[person], size: size)
          Text(verbatim: profiles[person]?.name.map(NotSentSection.line) ?? HomeKeyLabel.short(person))
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("alerts.person")
          Button("Remove", systemImage: "minus.circle.fill", role: .destructive) {
            alerts.change(account) { $0.people.removeAll { $0 == person } }
          }
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .accessibilityIdentifier("alerts.removePerson")
        }
      }
    } header: {
      Text("New posts of")
    } footer: {
      Text(
        """
        Choose up to \(AlertChoices.peopleLimit) people with “Notify me of new posts” in the menu of their profile. \
        Replies and reposts are left out. The list stays on this device: relays only see whose posts they are asked \
        for.
        """)
    }
    .task(id: people) { profiles = await alerts.profiles(of: people, storedFor: account) }
  }
}
