import HomeTimeline
import NostrKit
import Observation
import SwiftUI
import TimelineSources

extension UnicodeEmoji {
  /// Every emoji of the app's file. Reading it takes a moment, so it is first asked for off the main actor.
  static let inApp: UnicodeEmoji = {
    let file = Bundle.main.url(forResource: "emoji", withExtension: "txt")
    return UnicodeEmoji(file: file.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "")
  }()

  @concurrent
  static func read() async -> UnicodeEmoji { inApp }
}

/// The emoji to choose from (docs/spec.md, "Post detail") as one long list with an index, the same in the sheet
/// (`EmojiPicker`) and in the keyboard's place (`ComposerEmojiPanel`): what stands in it, and where it is.
@MainActor @Observable
final class EmojiBoardModel {
  enum Sign {
    case symbol(String)
    case emoji(ReactionEmoji)
  }

  /// Of the index: the top, an own section or a kind of the ordinary emoji.
  struct Entry: Identifiable {
    let id: EmojiBoard.Section.ID
    let title: String
    let sign: Sign
  }

  private(set) var board = EmojiBoard()
  /// Of a heading too: a row's number says where it stands.
  private(set) var rowHeight: CGFloat = 44
  /// The kinds are there before their emoji were read.
  private(set) var index = EmojiBoardModel.kinds
  /// The entry for what stands at the top edge. Only the index reads it, so the rows are not drawn again when it
  /// changes.
  private(set) var current: Entry.ID = EmojiBoardModel.top
  /// What a search found; nil: nothing is searched.
  private(set) var found: [ReactionEmoji]?
  var position = ScrollPosition()
  /// Counts the jumps to a section, for VoiceOver to go along.
  private(set) var jumps = 0

  /// As they were when it was opened: what is tapped must not move the others.
  @ObservationIgnored private(set) var last: [ReactionEmoji] = []
  @ObservationIgnored private var own = EmojiLists(list: nil, sets: [])
  @ObservationIgnored private var unicode: UnicodeEmoji?
  @ObservationIgnored private var columns = 0
  /// How far the list is scrolled.
  @ObservationIgnored private var offset: CGFloat = 0
  @ObservationIgnored private var isMoving = false
  /// A set came while the list moved.
  @ObservationIgnored private var isBehind = false

  /// When a set that came last moved rows that are looked at.
  @ObservationIgnored private var shifted: ContinuousClock.Instant?

  /// As many rows as the tallest phone shows.
  private static let mostShown = 24
  /// Two rows of a wide phone held sideways.
  private static let mostUsed = 60
  private static let top = "top"
  private static let (used, common) = ("used", "common")
  private static let kinds = UnicodeEmoji.Kind.allCases.map {
    Entry(id: $0.rawValue, title: $0.title, sign: .symbol($0.symbol))
  }

  // MARK: What stands in it

  /// Begins at the top with the emoji of an account.
  func open(_ emoji: AccountEmoji, _ activity: OwnActivityModel) {
    let used = activity.lastEmoji(Self.mostUsed)
    (last, own) = (used, emoji.lists)
    lay(at: .top)
    Task {
      let current = await emoji.current(used)
      // Another account may have it by now.
      guard last == used, current != used else { return }
      last = current
      layWhenResting()
    }
  }

  func readUnicode() async {
    guard unicode == nil else { return }
    unicode = await UnicodeEmoji.read()
    layWhenResting()
  }

  /// The account's list changed, or one of its sets came.
  func show(_ lists: EmojiLists) {
    own = lists
    layWhenResting()
  }

  func show(found: [ReactionEmoji]?) {
    guard found != nil || self.found != nil else { return }
    self.found = found
    lay(at: .top)
  }

  /// As many columns as fit, and rows as high as an emoji needs at this text size.
  func fit(into width: CGFloat, _ size: DynamicTypeSize) {
    guard width > 0 else { return }
    let side = EmojiGlyph.side(style: .title1, size: size)
    let (columns, height) = (max(4, Int((width - 24) / (side + 14))), max(44, side + 10))
    guard (columns, height) != (self.columns, rowHeight) else { return }
    (self.columns, rowHeight) = (columns, height)
    lay(at: .section)
  }

  private var sections: [EmojiBoard.Section] {
    if let found { return [EmojiBoard.Section(id: "found", title: nil, emoji: found)] }
    var sections = [
      EmojiBoard.Section(
        id: Self.used, title: String(localized: "Last used", comment: "A heading over emoji"),
        emoji: Array(last.prefix(2 * columns)))
    ]
    if last.count < columns {
      sections.append(
        EmojiBoard.Section(
          id: Self.common,
          title: String(localized: "Common", comment: "A heading over emoji: those people often react with"),
          emoji: UnicodeEmoji.common))
    }
    return sections + ownSections
      + UnicodeEmoji.Kind.allCases.map {
        EmojiBoard.Section(id: $0.rawValue, title: $0.title, emoji: unicode?.emoji(of: $0) ?? [])
      }
  }

  private var ownSections: [EmojiBoard.Section] {
    own.sections.map { section in
      let title =
        section.id.isEmpty
        ? String(localized: "Your emoji", comment: "A heading over the custom emoji of the account's own list")
        : EmojiSetRow.title(section.title)
      return EmojiBoard.Section(id: "own.\(section.id)", title: title, emoji: section.emoji)
    }
  }

  private func layWhenResting() {
    isBehind = isMoving
    if !isMoving { lay(at: .row) }
  }

  private enum Place {
    case top
    /// The row at the top edge stays there.
    case row
    /// The section at the top edge begins there: its rows are others.
    case section
  }

  private func lay(at place: Place) {
    guard columns > 0 else { return }
    isBehind = false
    let new = EmojiBoard(sections: sections, columns: columns)
    let offset =
      switch place {
      case .top: CGFloat.zero
      case .section: CGFloat(new.firstRow(of: section) ?? 0) * rowHeight
      case .row: self.offset + CGFloat(rowsAdded(by: new)) * rowHeight
      }
    if place == .row, movesRows(new) { shifted = .now }
    board = new
    if found == nil { index = entries }
    if offset != self.offset { position.scrollTo(y: offset) }
    scrolled(to: offset)
  }

  /// Above the row at the top edge.
  private func rowsAdded(by new: EmojiBoard) -> Int {
    let row = row(at: offset)
    guard offset > 0, board.rows.indices.contains(row) else { return 0 }
    let id = board.rows[row].id
    return (new.row(withID: id) ?? new.firstRow(of: id.section) ?? row) - row
  }

  /// A set comes in between rows that are looked at, as at the top, where nothing above can make room for it.
  private func movesRows(_ new: EmojiBoard) -> Bool {
    let row = max(0, row(at: offset))
    let shown = board.rows.dropFirst(row).prefix(Self.mostShown)
    return zip(shown, new.rows.dropFirst(row + rowsAdded(by: new))).contains { $0.id != $1.id }
  }

  /// Not right after rows moved that are looked at: a tap that was on its way then would pick what stands there now.
  func takesTaps(at now: ContinuousClock.Instant = .now) -> Bool {
    shifted.map { $0.duration(to: now) > .milliseconds(500) } ?? true
  }

  // MARK: Where it is

  /// The section at the top edge.
  @ObservationIgnored private var section: EmojiBoard.Section.ID = EmojiBoardModel.top

  /// Rounded: the list stands on whole pixels.
  private func row(at offset: CGFloat) -> Int { Int((offset / rowHeight + 0.01).rounded(.down)) }

  func scrolled(to offset: CGFloat) {
    self.offset = offset
    guard found == nil, let section = board.section(atRow: row(at: offset)) else { return }
    self.section = section
    let entry = [Self.used, Self.common].contains(section) ? Self.top : section
    if entry != current { current = entry }
  }

  func moves(_ isMoving: Bool) {
    self.isMoving = isMoving
    if !isMoving, isBehind { lay(at: .row) }
  }

  /// At once: nothing between is drawn, and none of its pictures is asked for.
  func jump(to entry: Entry.ID) {
    guard let row = entry == Self.top ? 0 : board.firstRow(of: entry) else { return }
    let offset = CGFloat(row) * rowHeight
    position.scrollTo(y: offset)
    scrolled(to: offset)
    jumps += 1
  }

  /// Where the last jump led.
  var heading: EmojiBoard.Section.ID { section }

  // MARK: The index

  private var entries: [Entry] {
    let first = board.sections.first?.title ?? ""
    return [Entry(id: Self.top, title: first, sign: .symbol("clock"))]
      + ownSections.compactMap { section in
        section.emoji.first.map { Entry(id: section.id, title: section.title ?? "", sign: .emoji($0)) }
      } + Self.kinds
  }

  /// With many own sections the ordinary emoji are far along the index, and the other way round: the way there.
  var crossing: Entry? {
    let own = index.dropFirst().dropLast(Self.kinds.count)
    guard own.count > 6 else { return nil }
    return Self.kinds.contains { $0.id == current } ? own.first : Self.kinds.first
  }
}

extension UnicodeEmoji.Kind {
  fileprivate var title: String {
    switch self {
    case .smileys: String(localized: "Smileys & Emotion", comment: "A kind of emoji")
    case .people: String(localized: "People & Body", comment: "A kind of emoji")
    case .animals: String(localized: "Animals & Nature", comment: "A kind of emoji")
    case .food: String(localized: "Food & Drink", comment: "A kind of emoji")
    case .activities: String(localized: "Activity", comment: "A kind of emoji: sports, games and festivities")
    case .travel: String(localized: "Travel & Places", comment: "A kind of emoji")
    case .objects: String(localized: "Objects", comment: "A kind of emoji")
    case .symbols: String(localized: "Symbols", comment: "A kind of emoji")
    case .flags: String(localized: "Flags", comment: "A kind of emoji")
    }
  }

  fileprivate var symbol: String {
    switch self {
    case .smileys: "face.smiling"
    case .people: "hand.wave"
    case .animals: "pawprint"
    case .food: "fork.knife"
    case .activities: "soccerball"
    case .travel: "car"
    case .objects: "lightbulb"
    case .symbols: "asterisk"
    case .flags: "flag"
    }
  }
}
