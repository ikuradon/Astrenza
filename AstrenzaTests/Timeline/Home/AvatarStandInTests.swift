import HTTPFetch
import NostrKit
import ResolverCore
import Resolvers
import SyncCore
import Testing

@testable import Astrenza
@testable import HomeTimeline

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
    var petnames = Petnames()
    petnames.give("Captain", to: person)
    #expect(!display.standsIn(for: person, petnames.profile(nil, of: person)), "the user's name for them is no profile")
    petnames.mask = PeopleMask()
    #expect(display.standsIn(for: person, petnames.profile(named, of: person)), "everybody is a planet")
    #expect(display.standsIn(for: person, petnames.profile(nil, of: person)), "whether they have a picture or not")
    #expect(display.landscapeStandsIn(for: person, petnames.profile(nil, of: person)))
    #expect(display.standsIn(for: person, HomeProfile(name: "Example", picture: nil)))
    #expect(display.standsIn(for: person, HomeProfile(name: "Example", picture: "not a url")))

    display.ended(url, .avatar, .failed)
    #expect(display.standsIn(for: person, named))
    display.ended(url, .avatar, .ready)
    #expect(!display.standsIn(for: person, named))

    display.lookedUp(ProfileLookupResult())
    #expect(!display.standsIn(for: person, nil), "nobody answered")
    display.lookedUp(ProfileLookupResult(notFound: [person]))
    #expect(display.standsIn(for: person, nil), "a relay has no profile of them")
    display.lookedUp(ProfileLookupResult(found: [person]))
    #expect(!display.standsIn(for: person, nil))
  }

  /// The landscape in a profile's header goes by the same rule, and by the header image alone.
  @Test func aLandscapeShowsOnceNoHeaderImageWillCome() {
    let display = ResolverDisplay()
    let banner = "https://media.example.com/banner.png"
    let named = HomeProfile(name: "Example", picture: nil, banner: banner)
    #expect(!display.landscapeStandsIn(for: person, nil), "the profile is on its way")
    #expect(!display.landscapeStandsIn(for: person, named), "the image is on its way")
    #expect(display.landscapeStandsIn(for: person, HomeProfile(name: "Example", picture: url)))
    display.lookedUp(ProfileLookupResult(notFound: [person]))
    #expect(display.landscapeStandsIn(for: person, nil), "a relay has no profile of them")

    display.ended(banner, ProfileHeader.bannerUse, .failed)
    #expect(display.landscapeStandsIn(for: person, named))
    display.mobileData = true
    #expect(!display.landscapeStandsIn(for: person, named), "a tap loads it")
    display.ended(banner, ProfileHeader.bannerUse, .notCached)
    #expect(!display.landscapeStandsIn(for: person, named))
  }

  /// The planet of a link card goes by it: until the page was read, could not be, or waits for a tap.
  @Test func aLinkedPageIsComingUntilItCouldNotBeRead() {
    let display = ResolverDisplay()
    let page = "https://news.example.com/story"
    #expect(!display.isComing(page: page), "nobody reads pages")
    display.images = ImageCache(pixelSizes: ImageCache.appPixelSizes, directory: nil) { _, _ in nil }
    #expect(display.isComing(page: page) && !display.isComing(page: "not a url"))
    display.ended(page: page, .failed)
    #expect(!display.isComing(page: page))
    display.ended(page: page, .read(nil))
    display.network = ResolveNetwork(mobileData: true)
    #expect(!display.isComing(page: page), "a tap loads it")
  }

  @Test func aPictureMobileDataHoldsBackIsAPlanetOnlyInThatMode() {
    let display = ResolverDisplay()
    let named = HomeProfile(name: "Example", picture: url)
    display.mobileData = true
    display.ended(url, .avatar, .notCached)
    #expect(display.standsIn(for: person, named))
    display.mobileData = false
    #expect(!display.standsIn(for: person, named), "it loads now")
  }

  /// A newer profile names another picture: the one before it stands while the other loads, or waits for a tap.
  @Test func aPictureStandsUntilTheOneOfANewerProfileIsThere() {
    let display = ResolverDisplay()
    let cache = ImageCache(pixelSizes: ImageCache.appPixelSizes, directory: nil) { _, _ in nil }
    display.images = cache
    let old = HomeResolverLayoutTests.picture(width: 90, height: 90)
    cache.keep(old, for: url, .avatar)
    let newer = HomeProfile(name: "Example", picture: "https://media.example.com/newer.png")
      .following(HomeProfile(name: "Example", picture: url))
    func former() -> DecodedImage? { display.formerImage(newer.formerPicture, before: newer.picture, .avatar) }
    #expect(former()?.cgImage === old.cgImage)
    display.mobileData = true
    #expect(former()?.cgImage === old.cgImage, "a tap loads the newer one")
    display.mobileData = false
    display.ended("https://media.example.com/newer.png", .avatar, .failed)
    #expect(former() == nil, "it is not theirs any more, and no other comes")
  }

  /// The line in a box is for a picture on its way: not for one that failed, waits for a tap or is there.
  @Test func onlyAPictureThatMayStillComeShowsThatItLoads() {
    let display = ResolverDisplay()
    #expect(!display.isComing(url, .media), "nothing loads pictures yet")
    let cache = ImageCache(pixelSizes: ImageCache.appPixelSizes, directory: nil) { _, _ in nil }
    display.images = cache
    #expect(display.isComing(url, .media) && !display.isComing("not a url", .media))
    display.mobileData = true
    #expect(!display.isComing(url, .media), "a tap loads it")
    display.mobileData = false
    display.ended(url, .media, .failed)
    #expect(!display.isComing(url, .media))
    display.ended(url, .media, .ready)
    cache.keep(HomeResolverLayoutTests.picture(width: 900, height: 300), for: url, .media)
    #expect(!display.isComing(url, .media))
  }

  /// Through a preview server pictures wait for no tap on mobile data, so only one that failed offers its load.
  @Test func onlyAFailedPictureWaitsForATapThroughAPictureServer() {
    let display = ResolverDisplay()
    display.network = ResolveNetwork(mobileData: true, picturesWait: false)
    #expect(!display.waitsForTap(url, .media), "it is on its way")
    display.ended(url, .media, .failed)
    #expect(display.waitsForTap(url, .media) && !display.waitsForTap(url, .mediaCell))
    display.mobileData = false
    #expect(!display.waitsForTap(url, .media), "on Wi-Fi it is tried again")
    display.network = ResolveNetwork(mobileData: true, picturesWait: true)
    #expect(display.waitsForTap(url, .mediaCell))
    display.network.picturesWait = false
    display.ended(url, .media, .ready)
    #expect(!display.waitsForTap(url, .media))
  }

  /// So does a link's card, whose page the server reads.
  @Test func onlyAPageThatCouldNotBeReadWaitsForATapThroughAPictureServer() {
    let display = ResolverDisplay()
    let page = "https://news.example.com/123"
    display.network = ResolveNetwork(mobileData: true, picturesWait: false)
    #expect(!display.waitsForTap(page: page), "it is on its way")
    display.ended(page: page, .failed)
    #expect(display.waitsForTap(page: page))
    display.mobileData = false
    #expect(!display.waitsForTap(page: page), "on Wi-Fi it is tried again")
    display.ended(page: page, .read(nil))
    display.network = ResolveNetwork(mobileData: true, picturesWait: false)
    #expect(!display.waitsForTap(page: page))
    display.network = ResolveNetwork(mobileData: true)
    #expect(display.waitsForTap(page: page))
  }
}
