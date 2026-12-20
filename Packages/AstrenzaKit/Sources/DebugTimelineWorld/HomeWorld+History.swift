import AstrenzaCore
import NostrKit

// Debug builds only (decision 0002, M2b-6b), like the modules it uses.
#if DEBUG
  extension HomeWorldPlan {
    /// Twelve history posts per author over the last two hours. The notes are drawn first; then the quotes and reposts
    /// take their targets from every other author's notes, but every other quote quotes, and every other repost
    /// reposts, a stranger's note no relay holds (returned second), drawn from `quoted`. The quoted ones take the three
    /// forms of `strangersQuotedNote` in turn.
    static func historyPosts(
      _ random: inout SeededRandom, quoted: inout SeededRandom
    ) -> (posts: [[Event]], lookedUp: [Event]) {
      var rolls: [[(createdAt: Int64, roll: Int64)]] = []
      for _ in authors {
        rolls.append(
          (0..<12).map { step in
            (World.epoch - 60 - Int64(step) * 600 - random.int64(in: 0...540), random.int64(in: 0...99))
          })
      }
      var posts: [[Event?]] = rolls.map { $0.map { _ in nil } }
      var notes: [Event] = []
      for (index, author) in authors.enumerated() {
        for (step, drawn) in rolls[index].enumerated() where !(drawn.roll < 10 || (40..<45).contains(drawn.roll)) {
          let note = post(author, createdAt: drawn.createdAt, roll: drawn.roll, at: (index, step), &random)
          posts[index][step] = note
          notes.append(note)
        }
      }
      var lookedUp: [Event] = []
      var quotes = 0
      var reposts = 0
      for (index, author) in authors.enumerated() {
        let others = notes.filter { $0.pubkey != author.publicKey }
        for (step, drawn) in rolls[index].enumerated() where posts[index][step] == nil {
          var target = others[Int(random.int64(in: 0...Int64(others.count - 1)))]
          if drawn.roll < 10 {
            reposts += 1
            if reposts % 2 == 1 {
              target = strangersNote(before: drawn.createdAt, lines: 1...8, label: "reposted \(index)-\(step)", &quoted)
              lookedUp.append(target)
            }
            posts[index][step] = author.sign(
              createdAt: drawn.createdAt, kind: 6, tags: [["e", target.id.hex], ["p", target.pubkey.hex]],
              content: "")
            continue
          }
          var tag: Tag = ["q", target.id.hex]
          quotes += 1
          if quotes % 2 == 1 {
            let note = strangersQuotedNote(
              before: drawn.createdAt, form: quotes / 2 % 3, at: (index, step), &quoted)
            lookedUp.append(note)
            tag = ["q", note.id.hex, lookupHint.string, stranger.publicKey.hex]
          }
          posts[index][step] = author.sign(
            createdAt: drawn.createdAt, kind: 1, tags: [tag],
            content: text(lines: Int(random.int64(in: 1...4)), label: "\(index)-\(step) quote", &random))
        }
      }
      return (posts.map { $0.compactMap { $0 } }, lookedUp)
    }

    /// A note of the stranger's, ten minutes to a day older than `createdAt`, that no relay holds.
    private static func strangersNote(
      before createdAt: Int64, lines: ClosedRange<Int64>, label: String, _ quoted: inout SeededRandom
    ) -> Event {
      stranger.sign(
        createdAt: createdAt - quoted.int64(in: 600...86_400), kind: 1,
        content: text(lines: Int(quoted.int64(in: lines)), label: label, &quoted))
    }

    /// A note of the stranger's that a quote quotes, ten minutes to a day older than `createdAt`, in the form `form`
    /// names: 0 under a content warning (its card covers it until a tap reveals it), 1 with a single picture without
    /// `imeta dim` (its box in the card learns its size), 2 of seven to nine lines (its card cuts the text at six).
    private static func strangersQuotedNote(
      before createdAt: Int64, form: Int, at position: (author: Int, step: Int), _ quoted: inout SeededRandom
    ) -> Event {
      let (index, step) = position
      let createdAt = createdAt - quoted.int64(in: 600...86_400)
      let label = "looked up \(index)-\(step)"
      switch form {
      case 0:
        return stranger.sign(
          createdAt: createdAt, kind: 1, tags: [["content-warning", "spoiler"]],
          content: text(lines: Int(quoted.int64(in: 1...6)), label: label, &quoted))
      case 1:
        let url = "https://media.example.com/quoted-\(index)-\(step).jpg"
        return stranger.sign(
          createdAt: createdAt, kind: 1, tags: [["imeta", "url \(url)", "m image/jpeg"]],
          content: text(lines: Int(quoted.int64(in: 1...4)), label: label, &quoted) + "\n" + url)
      default:
        return stranger.sign(
          createdAt: createdAt, kind: 1, content: text(lines: Int(quoted.int64(in: 7...9)), label: label, &quoted))
      }
    }

    /// One history note: mostly one to eight lines, some with media (a single picture with `imeta dim` or without, a
    /// grid of two to five pictures with or without, a video), a link or a content warning.
    private static func post(
      _ author: TestSigner, createdAt: Int64, roll: Int64, at position: (author: Int, step: Int),
      _ random: inout SeededRandom
    ) -> Event {
      let (index, step) = position
      var content = text(lines: Int(random.int64(in: 1...8)), label: "\(index)-\(step)", &random)
      var tags: [Tag] = []
      switch roll {
      case 10..<25, 70..<85:
        // Every picture note draws its size, so the stream, and every later note, is the same whatever its form.
        let width = random.int64(in: 400...2_000)
        let height = random.int64(in: 400...2_000)
        // A picture without `dim` learns its size when it loads (decision 0002, "Content-sized rows"), and the home
        // replay sizes the ones it shows from the pictures it answers: about one note in five is one, so every seed
        // shows some at rest. A grid's size is known from the event.
        let grid = (21..<25).contains(roll)
        let count = grid ? 2 + Int((width + height) % 4) : 1
        let dim = roll < 14 || (grid && width % 2 == 0)
        for item in 0..<count {
          let url = "https://media.example.com/\(index)-\(step)\(item == 0 ? "" : "-\(item)").jpg"
          content += "\n" + url
          tags.append(Tag(["imeta", "url \(url)"] + (dim ? ["dim \(width)x\(height)"] : []) + ["m image/jpeg"]))
        }
      case 25..<32:
        content += "\nhttps://media.example.com/\(index)-\(step).mp4"
      case 32..<40, 50..<70:
        // About one note in four links a page: the home replay answers the pages of the rows it shows at rest, and
        // every seed must ask enough of them that one grows its card and one is held through the fling.
        content += " https://example.com/article/\(index)-\(step)"
      case 45..<50:
        tags.append(["content-warning", "spoiler"])
      default:
        break
      }
      return author.sign(createdAt: createdAt, kind: 1, tags: tags, content: content)
    }

    static func text(lines: Int, label: String, _ random: inout SeededRandom) -> String {
      (0..<lines).map { line in
        let words = Int(random.int64(in: 2...14))
        return "\(label) line \(line) "
          + (0..<words).map { _ in "word" + String(random.int64(in: 0...999)) }
          .joined(separator: " ")
      }.joined(separator: "\n")
    }
  }
#endif
