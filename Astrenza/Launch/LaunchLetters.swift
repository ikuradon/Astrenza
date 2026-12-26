import CoreGraphics

/// The app's name and the other words that are drawn in cells.
enum LaunchLetters {
  /// The name, four points for a cell: where each letter's cells stand from the middle and the top of the name.
  static let name: [Letter] = {
    let signs = "Astrenza".compactMap { font[$0] }
    var left = 0
    let letters = signs.map { rows in
      defer { left += (rows[0].count) + 1 }
      return (left, rows)
    }
    return letters.map { from, rows in
      let cells = rows.enumerated().flatMap { row, line in
        line.enumerated().compactMap { column, sign in
          sign == "#" ? Cell(column: from + column, row: Letter.rows - rows.count + row) : nil
        }
      }
      return Letter(middle: (Double(from) + Double(rows[0].count) / 2) * 4 - Double(left - 1) * 2, cells: cells)
    }
  }()

  struct Cell { let column, row: Int }

  struct Letter {
    static let rows = 10
    static let columns = 58
    /// Where the first column stands from the middle of the name, in points.
    static let left = Double(-columns * 2)

    /// From the middle of the name, in points.
    let middle: Double
    let cells: [Cell]

    var rects: [CGRect] {
      cells.map { CGRect(x: Letter.left + Double($0.column) * 4, y: Double($0.row) * 4, width: 4, height: 4) }
    }
  }

  /// `text` in cells, from the left; `width` in cells.
  static func cells(of text: String) -> (cells: [Cell], width: Int) {
    var (cells, left) = ([Cell](), 0)
    for sign in text {
      let rows = (small[sign] ?? "...").split(separator: "|")
      for (row, line) in rows.enumerated() {
        for (column, mark) in line.enumerated() where mark == "#" {
          cells.append(Cell(column: left + column, row: row))
        }
      }
      left += (rows.first?.count ?? 0) + 1
    }
    return (cells, left - 1)
  }

  private static let font: [Character: [String]] = [
    "A": [
      "..####..", ".######.", "###..###", "##....##", "##....##", "##..####", "########", "####..##", "##....##",
      "##....##",
    ],
    "s": [".#####", "######", "##....", "#####.", ".#####", "....##", "######", "#####."],
    "t": [".##..", ".##..", "#####", "#####", ".##..", ".##..", ".##..", ".##..", ".####", "..###"],
    "r": ["##.##", "#####", "###..", "##...", "##...", "##...", "##...", "##..."],
    "e": [".#####.", "#######", "##...##", "#######", "#######", "##.....", "#######", ".#####."],
    "n": ["##.###.", "#######", "###..##", "##...##", "##...##", "##...##", "##...##", "##...##"],
    "z": ["######", "######", "...###", "..###.", ".###..", "###...", "######", "######"],
    "a": [".#####.", ".######", ".....##", ".######", "#######", "##...##", "#######", ".###.##"],
  ]

  private static let small: [Character: String] = [
    "0": ".###.|##.##|##.##|##.##|##.##|##.##|.###.", "1": "..##.|.###.|..##.|..##.|..##.|..##.|.####",
    "2": "####.|...##|...##|.###.|##...|##...|#####", "3": "####.|...##|...##|.###.|...##|...##|####.",
    "4": "##.##|##.##|##.##|#####|...##|...##|...##", "5": "#####|##...|##...|####.|...##|...##|####.",
    "6": ".###.|##...|##...|####.|##.##|##.##|.###.", "7": "#####|...##|...##|..##.|..##.|.##..|.##..",
    "8": ".###.|##.##|##.##|.###.|##.##|##.##|.###.", "9": ".###.|##.##|##.##|.####|...##|...##|.###.",
    ".": "..|..|..|..|..|##|##", " ": "...",
    "b": "##...|##...|####.|##.##|##.##|##.##|####.", "l": "##|##|##|##|##|##|##",
    "a": ".....|.....|.###.|...##|.####|##.##|.####", "z": ".....|.....|#####|..##.|.##..|##...|#####",
    "i": "##|..|##|##|##|##|##", "n": ".....|.....|####.|##.##|##.##|##.##|##.##",
    "g": ".....|.....|.####|##.##|##.##|##.##|.####|...##|.###.", "f": ".###|##..|####|##..|##..|##..|##..",
    "s": ".....|.....|.####|##...|.###.|...##|####.", "t": ".##.|.##.|####|.##.|.##.|.##.|..##",
    "™": "###.#.#|.#..###|.#..#.#",
  ]
}
