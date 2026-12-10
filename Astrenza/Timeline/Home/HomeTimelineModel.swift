import Foundation
import NostrKit
import Observation

/// The Home tab's timeline for the session's home sync (decision 0002, M2b-6b): `run()` builds a `HomeTimelineSource`
/// for the sync running now, feeds it the first page and then every batch the store inserts, with the context
/// `HomeFeed` reads off the main actor, and returns when the task is cancelled (a restart starts another home sync,
/// and the view runs it again: `AccountSession.homeStarts`). Pull-to-refresh runs the sync's resume.
@MainActor @Observable
final class HomeTimelineModel {
  /// `nil` until the first page is read.
  private(set) var source: HomeTimelineSource?
  /// Set when the store could not be read: the timeline shows what it has, and Home says so.
  private(set) var problem: String?
  @ObservationIgnored private let session: AccountSession
  /// Home is on screen: the source applies its changes once per display frame only then.
  @ObservationIgnored private var visible = false

  static let readProblem = "The timeline could not read this device's store. Relaunch the app to try again."

  init(session: AccountSession) {
    self.session = session
  }

  func run() async {
    source?.stop()
    source = nil
    problem = nil
    let inputs: HomeTimelineInputs
    do {
      guard let read = try await session.timelineInputs() else { return }
      inputs = read
    } catch {
      problem = Self.readProblem
      return
    }
    let feed = HomeFeed(store: inputs.store, authors: inputs.authors)
    let page: HomeStorePage
    do {
      page = try await feed.firstPage()
    } catch {
      problem = Self.readProblem
      page = HomeStorePage(events: [], context: [], cut: false)
    }
    guard !Task.isCancelled else { return }
    let source = HomeTimelineSource(authors: Set(inputs.authors))
    source.refreshAction = { [session] in await session.refresh() }
    source.start(page.events, context: page.context, cut: page.cut)
    self.source = source
    if visible { source.start() }
    for await batch in inputs.events {
      let context: [Event]
      do {
        context = try await feed.context(for: batch)
      } catch {
        problem = Self.readProblem
        context = []
      }
      source.receive(batch, context: context)
    }
    source.stop()
  }

  func appeared() {
    visible = true
    source?.start()
  }

  func disappeared() {
    visible = false
    source?.stop()
  }
}
