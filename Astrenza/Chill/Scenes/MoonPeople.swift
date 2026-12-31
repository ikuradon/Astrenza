import Foundation

/// Who sits on the far side of the moon, and who comes by.
enum MoonPeople {
  /// The stone's place.
  private static let x = 27
  private static let y = 145

  private static let sits = ChillSprite(
    "....#####....",
    "...#wwwww#...",
    "..#wwwwwll#..",
    "..#wwwwwwl#..",
    "..#lwwwwll#..",
    "..#dlwwlld#..",
    "...#dddddd#..",
    "..##wwwww##..",
    ".#ww#####ww#.",
    ".#w#mmmmm#l#.",
    "#ww#mwwwm#ll#",
    "#wl#mvvvm#ld#",
    "#wl#mmmmm#ld#",
    "#ld#mlllm#ld#",
    ".#d#mmmmm#d#.",
    ".#ll#####ll#.",
    "#wwwll#llldd#",
    ".###########.")
  private static let rabbit = ChillSprite(
    ".##...##.",
    "#ww#.#ww#",
    "#wp#.#pw#",
    "#ww#.#ww#",
    ".#ww#ww#.",
    ".#wwwww#.",
    "#wwwwwww#",
    "#wwwwwww#",
    "#wwwwwww#",
    ".#wwwww#.",
    "#wwwwwww#",
    "#wwwwwwl#",
    "#wwwwtwl#",
    "#lwwtttd#",
    ".##wwt##.")
  private static let hops = ChillSprite(
    "...##....",
    "..#ww#...",
    "..#ww#...",
    "..#ww##..",
    ".#wwwww#.",
    "#wwwkww#.",
    "#pwwwww##",
    ".##wwwwww#",
    ".#wwwwwwtt",
    ".#lwwwwlt#",
    "..#ll#ll#.")
  private static let heart = ChillSprite(".#.#.", "#####", "#####", ".###.", "..#..")
  /// The rabbit's, white with a dark edge.
  private static let coat: [Character: UInt8] = ["#": 1, "w": 8, "l": 7, "d": 6, "p": 9, "k": 1, "t": 11]

  static func drawSitting(on cells: ChillCells, looksUp: Bool) {
    cells.oval(Double(x + 9), Double(y + 20), 14, 3, 2)
    cells.oval(Double(x + 7), Double(y + 17), 12, 4.4) { spot in
      spot.down < -0.5 ? 7 : spot.across > 0.45 || spot.down > 0.55 ? 3 : spot.down < 0 ? 5 : 4
    }
    cells.draw(sits, x, y, ["#": 1, "w": 7, "l": 6, "d": 4, "m": 5, "v": 9])
    // The helmet shines, and the planet shines in it.
    cells.rect(x + 4 + (looksUp ? 1 : 0), y + 1, 2, 1, 8)
    cells.rect(x + 9, y + 2, 1, 4, 10)
    cells.set(x + 8, y + 1, 11)
  }

  /// The surprise: a rabbit comes, sits down beside, and both look.
  static func drawRabbit(on cells: ChillCells, _ frame: Int) {
    let home = x + 17
    let (comes, goes) = (Double(frame).part(0, 50), Double(frame).part(158, 205))
    func hop(_ part: Double) -> Double { abs(sin(part * .pi * 5)) * 7 }
    if goes > 0 {
      let (across, down) = (goes.mix(Double(home), 104), 155 + goes * 8 - hop(goes))
      cells.draw(hops, ChillCells.cell(across), ChillCells.cell(down), coat, isFlipped: true)
    } else if comes < 1 {
      let (across, down) = (comes.mix(104, Double(home)), 163 - comes * 8 - hop(comes))
      cells.draw(hops, ChillCells.cell(across), ChillCells.cell(down), coat)
    } else {
      drawRabbit(on: cells, home, 149 + (frame % 40 < 2 ? 1 : 0))
    }
    if frame > 84, frame < 128 { drawHeart(on: cells, home + 1, 141 - (frame - 84) / 9) }
  }

  static func drawRabbit(on cells: ChillCells, _ x: Int, _ y: Int) { cells.draw(rabbit, x, y, coat) }

  /// With a dark edge, as the planet may be behind it.
  static func drawHeart(on cells: ChillCells, _ x: Int, _ y: Int) {
    for (across, down) in [(1, 0), (-1, 0), (0, 1), (0, -1)] { cells.draw(heart, x + across, y + down, ["#": 1]) }
    cells.draw(heart, x, y, ["#": 9])
  }
}
