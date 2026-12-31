import Foundation
import HTTPFetch
import NostrKit
import RelayCore

/// The page each relay has about itself (NIP-11), asked at most once a day for the whole app, over launches (decision
/// 0002, "NIP-11 documents"). It is a connection too, and what could not be read was asked for again at every session
/// and every return, by each account's pool, signer and wallet for itself.
///
/// A page that cannot be read waits as long. When perhaps nobody was reached it does not: without a network, on one that
/// carries nothing, or behind the sign-in of a train's Wi-Fi, the relay heard nothing.
public actor RelayPages: RelayInformationFetcher {
  /// There is no page to read, as far as is known, or the relay is left alone now (`ConnectionLedger`).
  public struct Unreadable: Error, Hashable, Sendable {}

  static let day: Int64 = 86_400
  /// What a page says it supports is a stranger's list, and this many are kept of it, the lowest first.
  static let keptNIPs = 200

  private struct Page: Codable {
    var askedAt: Int64
    /// Nil: it could not be read.
    var document: RelayInformationDocument?
  }

  private let fetcher: any RelayInformationFetcher
  private let clock: any WallClock
  private let ledger: SharedConnectionLedger?
  private let file: URL?
  /// By the relays' addresses; nil until the file was read.
  private var pages: [String: Page]?
  private var asking: [RelayURL: Task<RelayInformationDocument, any Error>] = [:]

  /// `file`: where the pages are kept between launches. Nil keeps them in memory.
  public init(
    _ fetcher: any RelayInformationFetcher, file: URL?, ledger: SharedConnectionLedger? = nil,
    clock: any WallClock = SystemWallClock()
  ) {
    self.fetcher = fetcher
    self.file = file
    self.ledger = ledger
    self.clock = clock
  }

  public func fetch(_ relay: RelayURL) async throws -> RelayInformationDocument {
    if let page = known()[relay.string], isOfToday(page) {
      guard let document = page.document else { throw Unreadable() }
      return document
    }
    // Two accounts that start together ask once.
    if let task = asking[relay] { return try await task.value }
    guard ledger?.isHeld(relay) != true else { throw Unreadable() }
    let task = Task { try await ask(relay) }
    asking[relay] = task
    return try await task.value
  }

  private func ask(_ relay: RelayURL) async throws -> RelayInformationDocument {
    defer { asking[relay] = nil }
    do {
      var document = try await fetcher.fetch(relay)
      document.supportedNIPs = Array(Set(document.supportedNIPs.filter { $0 >= 0 }).sorted().prefix(Self.keptNIPs))
      keep(Page(askedAt: clock.unixSeconds, document: document), of: relay)
      return document
    } catch {
      if Self.reachedTheRelay(error) { keep(Page(askedAt: clock.unixSeconds, document: nil), of: relay) }
      throw error
    }
  }

  /// No answer in time says nothing about the relay, since that time also runs while its name is looked up and the
  /// connection is made. So one that hangs is asked with every return: else a tunnel would cost all pages for a day.
  private static func reachedTheRelay(_ error: any Error) -> Bool {
    switch error as? HTTPSLoadError {
    case .redirectRefused, .status, .tooLarge: true
    case .notHTTPS, .notAPublicHost, .network, .timedOut: false
    case nil: error is NostrDecodingError
    }
  }

  /// One dated later than now is of a clock that was ahead.
  private func isOfToday(_ page: Page) -> Bool {
    let now = clock.unixSeconds
    return page.askedAt <= now && page.askedAt > now - Self.day
  }

  // MARK: - The file

  private func known() -> [String: Page] {
    if let pages { return pages }
    let stored = file.flatMap { try? Data(contentsOf: $0) }
    let read = stored.flatMap { try? JSONDecoder().decode([String: Page].self, from: $0) } ?? [:]
    pages = read
    return read
  }

  /// Keeps the page, and drops those that count no more: which relays were asked is nobody's business after that. A
  /// file that cannot be written costs a question at the next launch.
  private func keep(_ page: Page, of relay: RelayURL) {
    var pages = known().filter { isOfToday($0.value) }
    pages[relay.string] = page
    self.pages = pages
    guard let file, let data = try? JSONEncoder().encode(pages) else { return }
    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? data.write(to: file, options: .atomic)
  }
}
