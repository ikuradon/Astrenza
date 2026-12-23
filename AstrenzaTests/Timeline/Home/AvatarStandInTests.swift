import HomeTimeline
import NostrKit
import Resolvers
import SyncCore
import Testing

@testable import Astrenza

/// When somebody's planet stands for their picture (docs/spec.md, "A post in a list"): not while a picture may still
/// come, so one never replaces a planet that showed for a moment.
@MainActor
struct AvatarStandInTests {
  let person = FixtureData.key(7)
  let url = "https://media.example.com/avatar.png"

  @Test func aPlanetShowsOnceNoPictureWillCome() {
    let display = ResolverDisplay()
    let named = HomeProfile(name: "Example", picture: url)
    #expect(!display.standsIn(for: person, nil), "the profile is on its way")
    #expect(!display.standsIn(for: person, named), "the picture is on its way")
    #expect(display.standsIn(for: person, HomeProfile(name: "Example", picture: nil)))
    #expect(display.standsIn(for: person, HomeProfile(name: "Example", picture: "not a url")))

    display.ended(avatar: url, .failed)
    #expect(display.standsIn(for: person, named))
    display.ended(avatar: url, .ready)
    #expect(!display.standsIn(for: person, named))

    display.lookedUp(ProfileLookupResult())
    #expect(!display.standsIn(for: person, nil), "nobody answered")
    display.lookedUp(ProfileLookupResult(notFound: [person]))
    #expect(display.standsIn(for: person, nil), "a relay has no profile of them")
    display.lookedUp(ProfileLookupResult(found: [person]))
    #expect(!display.standsIn(for: person, nil))
  }

  @Test func aPictureMobileDataHoldsBackIsAPlanetOnlyInThatMode() {
    let display = ResolverDisplay()
    let named = HomeProfile(name: "Example", picture: url)
    display.mobileData = true
    display.ended(avatar: url, .notCached)
    #expect(display.standsIn(for: person, named))
    display.mobileData = false
    #expect(!display.standsIn(for: person, named), "it loads now")
  }
}
