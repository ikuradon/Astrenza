import AlertCore
import Foundation
import HomeTimeline
import NostrKit
import StoreCore
import SwiftUI
import TimelineSources

/// "Notify me of new posts" of somebody, followed or not (docs/spec.md, "Notifications").
extension Alerts {
  /// Why nothing comes for somebody who was chosen, or why they were not chosen.
  enum BellProblem {
    /// Notifications are off, for the app or for this account. The choice counts once they are on.
    case off
    /// The account has as many people as it may.
    case full
  }

  /// The account is told of their new posts.
  func hasBell(_ person: PublicKey, for account: PublicKey) -> Bool {
    let choices = choices(of: account)
    return way != .off && choices.isOn && choices.people.contains(person)
  }

  /// For screens beside the settings, which read all of it themselves (`readState`).
  func readChoices(of account: PublicKey) {
    guard way != .off, let book = books.book(of: account, at: now()), choices[account] != book.choices else { return }
    choices[account] = book.choices
  }

  func setBell(_ isOn: Bool, on person: PublicKey, for account: PublicKey) -> BellProblem? {
    guard isOn else {
      change(account) { $0.people.removeAll { $0 == person } }
      return nil
    }
    var isFull = false
    change(account) { choices in
      guard !choices.people.contains(person) else { return }
      isFull = choices.people.count >= AlertChoices.peopleLimit
      if !isFull { choices.people.append(person) }
    }
    if isFull { return .full }
    return hasBell(person, for: account) ? nil : .off
  }

  /// What this device has of these people, with the names the account gave them.
  func profiles(of people: [PublicKey], storedFor account: PublicKey) async -> [PublicKey: HomeProfile] {
    guard !people.isEmpty, let store = try? backend.timelineStore(for: account) else { return [:] }
    let (stored, petnames) = (await Self.profiles(of: people, in: store), await backend.petnames(of: account))
    return people.reduce(into: [:]) { $0[$1] = petnames.profile(stored[$1], of: $1) }
  }

  @concurrent
  private nonisolated static func profiles(
    of people: [PublicKey], in store: any EventStore & Sendable
  ) async -> [PublicKey: HomeProfile] {
    let events = (try? store.events(matching: Filter(authors: people, kinds: [0]))) ?? []
    let profiles = events.compactMap { event in ProfileMetadata(event: event).map { (event.pubkey, HomeProfile($0)) } }
    return Dictionary(profiles) { newest, _ in newest }
  }
}

extension EnvironmentValues {
  /// Nil in lists without an account.
  @Entry var alerts: Alerts?
}

/// The entry of a profile's menu, and of the bell beside it.
struct PostBellButton: View {
  let alerts: Alerts
  let person: PublicKey
  let account: PublicKey
  @Binding var problem: Alerts.BellProblem?

  var body: some View {
    let isOn = alerts.hasBell(person, for: account)
    Button(
      isOn ? "Stop notifying me of new posts" : "Notify me of new posts", systemImage: isOn ? "bell.slash" : "bell"
    ) { problem = alerts.setBell(!isOn, on: person, for: account) }
    .accessibilityIdentifier("profile.bell")
  }
}

extension View {
  /// Reads what the account chose when the profile opens, and says why a bell does not ring.
  func saysWhyNoBell(
    _ problem: Binding<Alerts.BellProblem?>, alerts: Alerts?, account: PublicKey?, showSettings: ShowSettings?
  ) -> some View {
    task(id: account) { if let account { alerts?.readChoices(of: account) } }
      .makesWay { problem.wrappedValue = nil }
      .alert(
        problem.wrappedValue == .full ? "No more people" : "Notifications are off",
        isPresented: Binding(get: { problem.wrappedValue != nil }, set: { if !$0 { problem.wrappedValue = nil } }),
        presenting: problem.wrappedValue
      ) { _ in
        if let showSettings, let account, let alerts {
          Button("Open Settings") { showSettings.handler(alerts.way == .off ? .alerts : .accountAlerts(account)) }
        }
        Button("OK", role: .cancel) {}
      } message: { problem in
        switch problem {
        case .off: Text("You will be notified of this person's new posts once notifications are on.")
        case .full:
          Text("You can be notified of the new posts of \(AlertChoices.peopleLimit) people. Take somebody off first.")
        }
      }
  }
}
