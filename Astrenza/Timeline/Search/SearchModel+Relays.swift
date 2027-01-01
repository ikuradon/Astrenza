import Compose
import Foundation
import NostrKit
import RelayCore
import Sync
import SyncCore
import TimelineSources

extension AccountSession {
  /// Where words go when nobody says where; `nil`: no relay is known that searches. `list`: the account's newest search
  /// list (kind 10007); `mobileData`: fewer of them, for a search that is asked once. `scope`: the one list it stays in,
  /// and `person`, where the one whose posts it is writes, whom "My relays only" does not ask.
  func searchRelays(
    list: Event?, in scope: SearchScope? = nil, person: [RelayURL] = [], mobileData: Bool = false
  ) -> SearchRelays? {
    let searching = Set(state.relays.filter(\.value.searches).keys)
    if let scope, !scope.seenOn.isEmpty {
      return SearchRelays(timelineOf: scope.seenOn, searching: searching, mobileData: mobileData)
    }
    return SearchRelays(
      list: list, device: settings.searchRelay.flatMap(RouteDiscovery.usableRelay),
      readRelays: state.discovery.account?.ownReadRelays ?? [], searching: searching,
      person: settings.mode == .ownRelays ? [] : person, mobileData: mobileData)
  }
}

/// Asking relays for the words (NIP-50), and which ones.
extension SearchModel {
  /// Where the words go when the reader asks relays; `nil`: no relay is known that searches.
  var relays: SearchRelays? {
    guard isOnRelays else { return nil }
    return session.searchRelays(
      list: searchList, in: list?.scope, person: personsRelays, mobileData: session.state.mobileData)
  }

  /// Relays can have posts of the list searched.
  var isOnRelays: Bool { list?.scope.isOnRelays != false }

  /// What a timeline of the search is made from, once relays were asked for the words. Not of one in a single list.
  var kept: FilterDraft? {
    guard list == nil, case .ended(let relays, _) = asking, let words = askable else { return nil }
    return FilterDraft(account: session.account, searching: words, on: relays.relays)
  }

  /// The words may go to a relay (`SearchTerm.askable`).
  var isAskable: Bool { askable != nil }

  private var askable: String? { SearchTerm.askable(text, inList: list != nil) }

  /// Asks the relays for the words. What each finds shows below what is listed, in its order.
  func askRelays() {
    if case .running = asking { return }
    // Not only new rules for what is found: what is listed counts too, for a repeated text and for many posts.
    if let folding, folding != session.settings.spamFolding { read() }
    guard let relays, ask(relays) else { return }
    asking = .running(relays)
  }

  /// `pull`: what is found until it is over shows at its end (`pull()`). `false`: these words go to no relay.
  private func ask(_ relays: SearchRelays, until pull: PullRound? = nil) -> Bool {
    guard let asked = askable, let sync, let feed else { return false }
    let specs =
      list?.scope.questions(asked)
      ?? [QuerySpec(authors: [], kinds: [1], search: asked, pages: 1, recordsCoverage: false)]
    pulls.first.end()
    question = Task {
      var isUnanswered = false
      for var spec in specs where !Task.isCancelled {
        spec.relays = relays.relays
        let end = await find(spec, on: sync, from: feed, until: pull)
        isUnanswered = isUnanswered || PostDetailModel.isUnanswered(end)
      }
      if !Task.isCancelled { asking = .ended(relays, unanswered: isUnanswered) }
      pull?.hear(.ended)
    }
    return true
  }

  /// `nil`: the sync stopped first.
  private func find(
    _ spec: QuerySpec, on sync: any AccountSync, from feed: SearchFeed, until pull: PullRound?
  ) async -> QueryEnd? {
    for await update in await sync.query(spec, readsLocal: false) {
      switch update {
      case .answered(let answers):
        pull?.hear(answers)
        if pull == nil { pulls.first.hear(answers) }
      case .found(let events):
        // What this device has comes first, as far as it was read by then, and a post is listed once.
        await reading?.value
        guard !Task.isCancelled, let page = try? await feed.found(events), !Task.isCancelled else { continue }
        finds.append(page)
        if let pull, pull.answer == nil { continue }
        source.append(found: page)
        judgeAgain(after: page)
      case .ended(let end):
        if end == .complete { pull?.hear(.answered) }
        return end
      case .local, .stored: continue
      }
    }
    return nil
  }

  /// A pull searches again for the words there are: this device, and the relays when they were asked for these words. By
  /// a pull alone the words go to nobody. What is listed stays until the pull is over, and for good when no relay
  /// answered.
  func pull() async {
    guard let searched = words, let feed else { return }
    session.refreshMutes()
    await Task {
      let pull = pulls.begin()
      let before = Set(source.stored + source.found)
      var answer = PullRule.Answer.answered
      if let relays = asked {
        if pull.answer == nil {
          question?.cancel()
          let earlier = finds
          finds = []
          if !ask(relays, until: pull) { pull.hear(.ended) }
          await pull.over()
          guard words == searched else { return }
          // Below the new ones: a relay that does not answer now found them before.
          finds += earlier
        }
        answer = await pull.over()
      } else {
        pull.hear(.ended)
        // Whether there is a network says nothing of this device, which answers at once: the planet turns first.
        await session.pullHost.wait(PullRule.Times.least)
        guard words == searched else { return }
      }
      if answer == .answered {
        read()
        await reading?.value
        guard words == searched, self.feed === feed else { return }
        for page in finds {
          source.append(found: page)
          judgeAgain(after: page)
        }
      }
      pulls.end(answer, hasNew: !before.isSuperset(of: source.stored + source.found))
    }.value
  }

  /// The relays these words went to.
  private var asked: SearchRelays? {
    switch asking {
    case .notAsked: nil
    case .running(let relays), .ended(let relays, _): relays
    }
  }

  /// Keeps the relay entered with the account's settings, for later searches; it is asked nothing yet.
  func addRelay() async {
    do {
      let address = newRelay.trimmingCharacters(in: .whitespacesAndNewlines)
      let entry = try OwnRelays.entry(address, addedTo: [])
      if await keep(RouteDiscovery.usableRelay(entry.url)) { newRelay = "" }
    } catch .containsPrivateKey {
      newRelay = ""
      keysTaken += 1
      relayRefusal = String(localized: "That was a private key. It was taken out of the field and is kept nowhere.")
    } catch .index {
      relayRefusal = String(localized: "This relay only holds profiles and lists. It has no posts to search.")
    } catch {
      relayRefusal = String(
        localized: "This is not a usable relay. A relay address starts with wss:// and names a public host.")
    }
  }

  func forgetRelay() async { _ = await keep(nil) }

  private func keep(_ relay: RelayURL?) async -> Bool {
    var settings = session.settings
    settings.searchRelay = relay?.string
    do {
      try await session.apply(settings)
      relayRefusal = nil
      return true
    } catch {
      relayRefusal = String(localized: "The relay could not be saved.")
      return false
    }
  }
}
