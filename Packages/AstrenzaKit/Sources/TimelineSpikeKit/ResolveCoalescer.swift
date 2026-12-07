/// How often the coalescer releases a batch.
public enum CoalescingMode: Hashable, Sendable {
  /// One batch per tick; the app ticks once per display frame.
  case everyTick
  /// At most one batch per `window` seconds (plan 4.5 c: 100 ms under load).
  case window(seconds: Double)

  /// The 100 ms window from plan 4.5 (c).
  public static let loadWindow = CoalescingMode.window(seconds: 0.1)
}

/// One batch of due items, released by one tick.
public struct CoalescedBatch<Item: Sendable>: Sendable {
  public let time: Double
  /// Due items in deterministic order: due time, then scheduling order.
  public let items: [Item]
}

/// Collects scheduled items and releases everything that is due as exactly one batch per tick.
/// Pure and clock-free: the caller passes `now` (in the app, the display-link timestamp).
///
/// Items can be held back by an `isAllowed` predicate (for example growth that a phase does not
/// permit yet). A held item stays pending and is offered again on later ticks; nothing is dropped
/// and nothing is released twice.
public struct ResolveCoalescer<Item: Sendable>: Sendable {
  public let mode: CoalescingMode
  private var heap: [Entry] = []
  private var nextSequence: UInt64 = 0
  private var lastEmission: Double?

  private struct Entry: Sendable {
    let due: Double
    let sequence: UInt64
    let item: Item

    func precedes(_ other: Entry) -> Bool {
      due < other.due || (due == other.due && sequence < other.sequence)
    }
  }

  public init(mode: CoalescingMode = .everyTick) {
    self.mode = mode
  }

  /// Number of items not yet released.
  public var pendingCount: Int { heap.count }

  /// Earliest due time among pending items.
  public var nextDueTime: Double? { heap.first?.due }

  public mutating func schedule(_ item: Item, dueAt due: Double) {
    push(Entry(due: due, sequence: nextSequence, item: item))
    nextSequence += 1
  }

  /// Releases all items due at `now` (and allowed) as one batch, or `nil` when nothing is released.
  /// In window mode a tick inside the window after the previous batch releases nothing.
  public mutating func tick(now: Double, isAllowed: (Item) -> Bool = { _ in true }) -> CoalescedBatch<Item>? {
    if case .window(let seconds) = mode, let lastEmission, now - lastEmission < seconds {
      return nil
    }
    var released: [Item] = []
    var held: [Entry] = []
    while let top = heap.first, top.due <= now {
      let entry = pop()
      if isAllowed(entry.item) {
        released.append(entry.item)
      } else {
        held.append(entry)
      }
    }
    for entry in held { push(entry) }
    guard !released.isEmpty else { return nil }
    lastEmission = now
    return CoalescedBatch(time: now, items: released)
  }

  /// Releases every pending item regardless of due time (for teardown and tests).
  public mutating func drainAll() -> [Item] {
    var items: [Item] = []
    while !heap.isEmpty { items.append(pop().item) }
    return items
  }

  // MARK: Binary min-heap on (due, sequence)

  private mutating func push(_ entry: Entry) {
    heap.append(entry)
    var child = heap.count - 1
    while child > 0 {
      let parent = (child - 1) / 2
      guard heap[child].precedes(heap[parent]) else { break }
      heap.swapAt(child, parent)
      child = parent
    }
  }

  private mutating func pop() -> Entry {
    let top = heap[0]
    let last = heap.removeLast()
    if !heap.isEmpty {
      heap[0] = last
      var parent = 0
      while true {
        let left = parent * 2 + 1
        let right = left + 1
        var smallest = parent
        if left < heap.count && heap[left].precedes(heap[smallest]) { smallest = left }
        if right < heap.count && heap[right].precedes(heap[smallest]) { smallest = right }
        if smallest == parent { break }
        heap.swapAt(parent, smallest)
        parent = smallest
      }
    }
    return top
  }
}
