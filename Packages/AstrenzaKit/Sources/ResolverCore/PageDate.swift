/// When a page says it was published (`article:published_time` and its kin): ISO 8601, as sites write it, with or
/// without the time, its seconds and its place on the earth. Anything else, and a year no page on the web is from, is no
/// date.
public enum PageDate {
  /// The years a page can be from.
  static let years = 1990...2100

  /// In Unix seconds. A day alone is its noon in UTC, which is the same day nearly everywhere.
  public static func seconds(_ text: String) -> Int64? {
    // The longest form has 35 characters: what is longer is none.
    guard text.utf8.count <= 64 else { return nil }
    var rest = text.trimmingASCIIWhitespace()[...]
    guard let year = number(&rest, digits: 4), years.contains(year), take("-", &rest),
      let month = number(&rest, digits: 2), (1...12).contains(month), take("-", &rest),
      let day = number(&rest, digits: 2), (1...days(in: month, of: year)).contains(day)
    else { return nil }
    let midnight = Int64(daysSince1970(year, month, day)) * 86_400
    guard !rest.isEmpty else { return midnight + 43_200 }
    guard take("T", &rest) || take("t", &rest) || take(" ", &rest),
      let hour = number(&rest, digits: 2), hour < 24, take(":", &rest),
      let minute = number(&rest, digits: 2), minute < 60
    else { return nil }
    var second = 0
    if take(":", &rest) {
      guard let read = number(&rest, digits: 2), read <= 60 else { return nil }
      second = read
      if take(".", &rest) || take(",", &rest) { rest = rest.drop { $0.isASCII && $0.isNumber } }
    }
    guard let offset = offset(rest) else { return nil }
    return midnight + Int64(hour * 3_600 + minute * 60 + second - offset)
  }

  /// East of Greenwich, in seconds. Without one the time is taken for UTC: nobody says whose it is.
  private static func offset(_ text: Substring) -> Int? {
    var rest = text.drop { $0 == " " }
    if rest.isEmpty || rest == "Z" || rest == "z" { return 0 }
    let isWest = take("-", &rest)
    guard isWest || take("+", &rest), let hours = number(&rest, digits: 2), hours <= 14 else { return nil }
    _ = take(":", &rest)
    guard let minutes = rest.isEmpty ? 0 : number(&rest, digits: 2), minutes < 60, rest.isEmpty else { return nil }
    return (hours * 3_600 + minutes * 60) * (isWest ? -1 : 1)
  }

  private static func take(_ sign: Character, _ text: inout Substring) -> Bool {
    guard text.first == sign else { return false }
    text.removeFirst()
    return true
  }

  private static func number(_ text: inout Substring, digits: Int) -> Int? {
    let read = text.prefix(digits)
    guard read.count == digits, read.allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
    text.removeFirst(digits)
    return Int(read)
  }

  private static func days(in month: Int, of year: Int) -> Int {
    switch month {
    case 2: year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400)) ? 29 : 28
    case 4, 6, 9, 11: 30
    default: 31
    }
  }

  /// Of the Gregorian calendar, whose year is counted from March here: the leap day is its last.
  private static func daysSince1970(_ year: Int, _ month: Int, _ day: Int) -> Int {
    let (year, month) = month > 2 ? (year, month - 3) : (year - 1, month + 9)
    return 365 * year + year / 4 - year / 100 + year / 400 + (153 * month + 2) / 5 + day - 1 - 719_468
  }
}
