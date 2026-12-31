#if DEBUG
  import NostrKit

  /// In the fixture `account-quotes`: posts with a quote at every place of their text, by people the account does not
  /// follow. Newer than every other post.
  extension FixtureTimeline {
    static let quotesInText: [Event] = {
      let steps = (1...16).map { "Step \($0) of the way down to the quay." }
      let picture = harbourPictures[0]
      let tower = quoted(141, "Tower Clock", "The ferry leaves at nine, whatever the tower clock says.")
      let baker = quoted(
        142, "Early Oven", "Forty loaves before six.\nThe first one is always for the ferryman.\nHe never says a word.")
      let (ferry, loaves) = (tower[1], baker[1])
      return tower + baker + [
        quotingPost(3, minutes: 76, "Somebody wrote \(code(for: ferry)) and I ran all the way down for nothing."),
        quotingPost(
          4, minutes: 75,
          "\(code(for: loaves))\nThis is why the whole street smells of bread, and why nobody here needs an alarm clock."
        ),
        quotingPost(
          5, minutes: 74,
          (steps.prefix(4) + [code(for: ferry)] + steps.dropFirst(4)).joined(separator: "\n")),
        quotingPost(
          6, minutes: 73, (steps.prefix(12) + [code(for: ferry), "And then I was late."]).joined(separator: "\n")),
        quotingPost(
          7, minutes: 72, "The lamps go out one by one. \(picture)\n\(code(for: ferry))",
          tags: [["imeta", "url \(picture)", "m image/jpeg", "dim 1600x1200", "alt Synthetic hills by the water"]]),
        quotingPost(2, minutes: 71, "First \(code(for: ferry)) then \(code(for: loaves)) and then the day begins."),
      ]
    }()

    private static func quoted(_ author: Int, _ name: String, _ text: String) -> [Event] {
      [
        event(author: author, at: start, kind: 0, tags: [], content: #"{"name":"\#(name)"}"#),
        event(author: author, at: start - 500, kind: 1, tags: [], content: text),
      ]
    }

    private static func quotingPost(_ author: Int, minutes: Int64, _ text: String, tags: [Tag] = []) -> Event {
      event(author: author, at: start + 39 * 600 + minutes * 60, kind: 1, tags: tags, content: text)
    }

    private static func code(for note: Event) -> String { (try? NostrURI.uri(for: .note(note.id))) ?? "" }
  }
#endif
