import CoreGraphics
import Foundation

/// The surprises of chill mode as little pictures, for "What was found".
enum ChillFound {
  /// `isShape`: only what is of it, without a ground, for its shadow.
  static func picture(of surprise: AppSurprise, isShape: Bool) -> CGImage? {
    let (x, y) = (49, 70)
    switch surprise {
    case .fingerDrawing:
      let drawing = FingerDrawing.all[1].cells(at: 96)
      return cut(54, RainInk.colors) { cells in
        for index in 0..<ChillCells.count {
          let (row, column) = index.quotientAndRemainder(dividingBy: ChillCells.columns)
          let mist: UInt8 = ChillGrain.clouds(Double(column) * 0.1, Double(row) * 0.1, 8) > 0.5 ? 5 : 4
          if drawing.contains(index) { cells.cells[index] = 1 } else if !isShape { cells.cells[index] = mist }
        }
      }
    case .marshmallow:
      return cut(27, FireInk.colors) { Marshmallow.draw(on: $0, x - 8, y - 9, done: 0.8) }
    case .rabbit:
      return cut(27, MoonInk.colors) { cells in
        MoonPeople.drawRabbit(on: cells, x - 6, y - 5)
        MoonPeople.drawHeart(on: cells, x + 4, y - 11)
      }
    default: return nil
    }
  }

  /// A square of so many cells round the middle. With 54 or 27 of them a cell is a whole number of pixels.
  private static func cut(_ side: Int, _ colors: [UInt32], _ draw: (ChillCells) -> Void) -> CGImage? {
    ChillCells.sheet(draw).image(colors)?.cropping(
      to: CGRect(x: 49 - side / 2, y: 70 - side / 2, width: side, height: side))
  }
}
