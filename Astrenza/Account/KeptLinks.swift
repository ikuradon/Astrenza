import Foundation
import TimelineSources

/// What the account's lists learned of link pages and pictures (`HomeLinkMemory`), kept across launches in a file: the
/// next one shows cards and pictures in their shape at once, and on mobile data every card whose page was read. Nothing
/// is lost with the file but that.
@MainActor
final class KeptLinks {
  let memory = HomeLinkMemory()
  private let file: LinkMemoryFile?
  private var reading: Task<Void, Never>?
  /// The next write, while it waits for more to be learned.
  private var waiting: Task<Void, Never>?
  private var writing: Task<Void, Never>?
  private var isBehind = false
  private var isClosed = false

  /// How long what was learned waits to be written: a list being read learns something with every screen.
  static let pause = Duration.seconds(10)

  /// `file`: nil keeps nothing.
  init(file: LinkMemoryFile?) {
    self.file = file
    guard let file else { return }
    memory.changed = { [weak self] in self?.fallBehind() }
    reading = Task { [memory] in
      if let kept = await Task.detached(priority: .userInitiated, operation: { file.read() }).value {
        memory.restore(kept)
      }
    }
  }

  /// Returns once the memory has what was kept. A list that is built before starts without it.
  func opened() async { await reading?.value }

  private func fallBehind() {
    isBehind = true
    guard waiting == nil, !isClosed else { return }
    waiting = Task { [weak self] in
      try? await Task.sleep(for: Self.pause)
      guard !Task.isCancelled else { return }
      await self?.save()
    }
  }

  /// Writes what is not written yet, now. The app may not live on: it left the screen.
  func save() async {
    waiting?.cancel()
    waiting = nil
    if isBehind, !isClosed, let file {
      isBehind = false
      writing = Task.detached(priority: .utility) { [writing, kept = memory.kept] in
        await writing?.value
        file.write(kept)
      }
    }
    await writing?.value
  }

  /// Writes for the last time: once it returned, nothing brings the file back.
  func close() async {
    await opened()
    await save()
    isClosed = true
  }
}

/// The file of one account, in the caches directory: it is in no backup, and the system may delete it.
struct LinkMemoryFile: Sendable {
  let url: URL

  func read() -> HomeLinkMemory.Kept? {
    (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(HomeLinkMemory.Kept.self, from: $0) }
  }

  func write(_ kept: HomeLinkMemory.Kept) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? JSONEncoder().encode(kept).write(to: url, options: .atomic)
  }
}
