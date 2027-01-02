import Foundation
import HomeTimeline
import NostrKit
import StoreCore
import Sync
import TimelineSources

/// Reading this device's store for the words.
extension SearchModel {
  static let readProblem = String(localized: "This device's store could not be searched.")

  /// The words looked for on this device: an address may be one of a stored profile.
  var words: SearchWords? {
    switch term {
    case .words(let words), .address(_, let words): words
    case .empty, .privateKey, .person, .post, .hashtag: nil
    }
  }

  func read(after pause: Duration? = nil) {
    reading?.cancel()
    filling?.cancel()
    guard let words else {
      startOver()
      isReading = false
      return
    }
    isReading = true
    reading = Task {
      if let pause { try? await Task.sleep(for: pause) }
      guard !Task.isCancelled else { return }
      // Without a feed the run has not begun: it reads, unless it could not start.
      guard let feed else {
        if hasNoStore { isReading = false }
        return
      }
      await read(words, from: feed)
    }
  }

  private func startOver() {
    source.clear()
    (below, showsEveryone, listed) = (nil, false, nil)
  }

  private func read(_ words: SearchWords, from feed: SearchFeed) async {
    do {
      let people = try await people(words, from: feed)
      let folding = session.settings.spamFolding
      await feed.fold(by: session.spamRules())
      guard !Task.isCancelled else { return }
      startOver()
      self.folding = folding
      source.show(people: people)
      listed = words
      if case .words = term { try await readPosts(words, limit: SearchFeed.pageLimit, from: feed) }
      problem = nil
    } catch {
      // What the search before listed stays, and is not read on.
      if !Task.isCancelled { (problem, isReading) = (Self.readProblem, false) }
      return
    }
    fill(words, to: SearchFeed.pageLimit, from: feed)
  }

  private func people(_ words: SearchWords, from feed: SearchFeed) async throws -> [SearchPerson] {
    guard list == nil else { return [] }
    var follows = Set(await sync?.homeAuthors() ?? [])
    follows.remove(session.account)
    return try await feed.people(words, follows: follows, petnames: session.writer.petnames.shown)
  }

  /// Profiles came: the people listed for the words are read again. The posts stay as they are.
  func readPeople(from feed: SearchFeed) async {
    guard let words, listed == words, let people = try? await people(words, from: feed) else { return }
    // Another text was typed meanwhile, or its results are listed already.
    guard self.words == words, listed == words, people != source.people else { return }
    source.show(people: people)
  }

  private func readPosts(_ words: SearchWords, limit: Int, from feed: SearchFeed) async throws {
    let posts = try await feed.posts(words, below: below, limit: limit)
    try Task.checkCancellation()
    source.append(stored: posts.page)
    below = posts.next
    judgeAgain(after: posts.page)
  }

  /// Reads the store on until `count` posts of it are listed or all of it is read, a few steps at a time.
  private func fill(_ words: SearchWords, to count: Int, from feed: SearchFeed) {
    filling = Task {
      do {
        while below != nil, source.stored.count < count {
          try await readPosts(words, limit: count - source.stored.count, from: feed)
        }
      } catch {
        if !Task.isCancelled { problem = Self.readProblem }
      }
      if !Task.isCancelled { isReading = false }
    }
  }

  /// More stored posts may have the words than show.
  var hasMore: Bool { below != nil }

  func showMore() {
    guard let words, let feed, hasMore, !isReading else { return }
    isReading = true
    fill(words, to: source.stored.count + SearchFeed.pageLimit, from: feed)
  }
}
