import Foundation
import Testing

@testable import Astrenza

/// Tonight's moon, against the times astronomers give for it.
struct SkyMoonTests {
  private func moon(_ time: String, _ zone: String = "Asia/Tokyo") throws -> SkyMoon {
    SkyMoon(on: try Date(time, strategy: .iso8601), in: try #require(TimeZone(identifier: zone)))
  }

  /// Full on 24 December 2026 at 01:28, last quarter on the 30th at 18:59, new on 7 January 2027 at 20:24, first
  /// quarter on the 15th at 20:34, all by Greenwich.
  @Test(arguments: [
    ("2026-12-24T19:00:00+09:00", "Asia/Tokyo", SkyMoon.Name.full),
    ("2026-12-23T19:00:00-05:00", "America/New_York", .full),
    ("2026-12-31T19:00:00+09:00", "Asia/Tokyo", .lastQuarter),
    ("2026-12-30T19:00:00+00:00", "Europe/London", .lastQuarter),
    ("2027-01-08T19:00:00+09:00", "Asia/Tokyo", .new),
    ("2027-01-07T19:00:00+00:00", "Europe/London", .new),
    ("2027-01-16T19:00:00+09:00", "Asia/Tokyo", .firstQuarter),
  ])
  func aQuarterIsNamedOnTheDayItFallsOn(_ time: String, _ zone: String, _ name: SkyMoon.Name) throws {
    let moon = try moon(time, zone)
    #expect(moon.name == name)
    #expect(moon.isQuarter)
  }

  @Test func theNightsBetweenHaveTheirNames() throws {
    #expect(try moon("2027-01-10T19:00:00+09:00").name == .night(3))
    #expect(try moon("2026-12-26T19:00:00+09:00").name == .night(18))
    // Until five in the morning it is still the evening before.
    #expect(try moon("2026-12-27T04:30:00+09:00") == moon("2026-12-26T19:00:00+09:00"))
    #expect(try moon("2027-01-12T19:00:00+09:00").name == .growing)
    let old = try moon("2027-01-04T19:00:00+09:00")
    #expect(old.name == .thin)
    #expect(abs(old.age - 26.5) < 0.6)
  }

  @Test func southOfTheEquatorTheOtherSideIsLit() throws {
    let night = "2027-01-12T10:00:00Z"
    for zone in ["Australia/Sydney", "America/Sao_Paulo", "America/Argentina/Ushuaia", "Pacific/Auckland"] {
      #expect(try moon(night, zone).isMirrored, "\(zone)")
    }
    for zone in ["Asia/Tokyo", "Europe/Berlin", "America/New_York", "UTC"] {
      #expect(try !moon(night, zone).isMirrored, "\(zone)")
    }
  }
}
