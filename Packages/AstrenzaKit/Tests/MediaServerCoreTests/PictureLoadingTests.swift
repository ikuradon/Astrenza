import AstrenzaCore
import Foundation
import Testing

@testable import MediaServerCore

/// Where a picture comes from on which network (docs/spec.md, "Picture server"), and when the server is left alone.
struct PictureLoadingTests {
  static func settings(asksSite: Bool = true) -> MediaServerSettings {
    var settings = MediaServerSettings()
    (settings.server, settings.asksSite) = ("media.example.com", asksSite)
    return settings
  }

  @Test func withoutAServerPicturesWaitForATapOnMobileData() {
    for (network, byItself) in [
      (PictureNetwork.wifi, [PictureLoading.Source.site]), (.mobileData, []), (.lowData, []),
    ] {
      let loading = PictureLoading(network: network, settings: MediaServerSettings(), state: .unknown)
      #expect(loading.byItself == byItself && loading.onTap == [.site], "\(network)")
    }
  }

  @Test func throughTheServerTheyLoadOnMobileDataAndTheOriginalSiteIsAskedOnWiFiOrOnATap() {
    func loading(_ network: PictureNetwork, _ state: MediaServerState = .works, asksSite: Bool = true)
      -> PictureLoading
    {
      PictureLoading(network: network, settings: Self.settings(asksSite: asksSite), state: state)
    }
    let (light, strong) = (PictureLoading.Source.server(.light), PictureLoading.Source.server(.strong))
    #expect(loading(.wifi).byItself == [light, .site])
    #expect(loading(.mobileData).byItself == [strong] && loading(.mobileData).onTap == [strong, .site])
    #expect(loading(.lowData).waitsForTap && loading(.lowData).onTap == [strong, .site])
    // A pause is no refusal: the pictures of a minute offer their load, the next ones come by themselves.
    #expect(!loading(.mobileData, .fails).waitsForTap)
    // The server does not take the phone: as without one, and on Wi-Fi it is still asked, once a day.
    #expect(loading(.mobileData, .refuses(.notAllowed)).waitsForTap)
    #expect(loading(.wifi, .refuses(.signIn)).byItself == [light, .site])
    // The user wants no site to see the phone.
    for network in [PictureNetwork.wifi, .mobileData, .lowData] {
      #expect(!loading(network, asksSite: false).onTap.contains(.site))
      #expect(!loading(network, .refuses(.signIn), asksSite: false).byItself.contains(.site))
    }
  }

  @Test func lowDataModeCountsUnlessTheUserTurnedMobileDataModeOff() {
    #expect(PictureNetwork(mobileData: true, isConstrained: true) == .lowData)
    #expect(PictureNetwork(mobileData: true, isConstrained: false) == .mobileData)
    #expect(PictureNetwork(mobileData: false, isConstrained: true) == .wifi)
  }

  /// Settings of an earlier or a later version keep what can be read.
  @Test func settingsThatCannotBeReadAreAsTheyWereNeverSet() throws {
    let kept = #"{"server":"media.example.com","strengthOnWiFi":85,"strengthOnMobileData":7,"new":1}"#
    let settings = try JSONDecoder().decode(MediaServerSettings.self, from: Data(kept.utf8))
    #expect(settings.server == "media.example.com" && settings.strengthOnWiFi == .lightest)
    #expect(settings.strengthOnMobileData == .strong && settings.asksSite)
    #expect(try JSONDecoder().decode(MediaServerSettings.self, from: JSONEncoder().encode(settings)) == settings)
  }

  // MARK: - The gate

  /// `#expect` takes no mutating call on a value.
  final class Box {
    var gate = MediaServerGate()

    func mayAsk(now: Instant, insists: Bool = false) -> Bool { gate.mayAsk(now: now, insists: insists) }
  }

  @Test func aSilentServerIsLeftAloneForAMinuteAndThenAskedOnce() {
    let box = Box()
    let now = Instant.seconds(100)
    for _ in 0..<3 {
      #expect(box.mayAsk(now: now) && box.gate.state == .unknown)
      box.gate.heardNothing(now: now)
    }
    #expect(box.gate.state == .fails && !box.mayAsk(now: now + .seconds(59)))
    // The only way to a picture the user asked for.
    #expect(box.mayAsk(now: now + .seconds(59), insists: true))
    let later = now + .minutes(3)
    #expect(box.mayAsk(now: later) && !box.mayAsk(now: later), "one tries, the others do not wait for it")
    box.gate.heardNothing(now: later + .seconds(8))
    #expect(!box.mayAsk(now: later + .seconds(60)))
    let atLast = later + .minutes(2)
    #expect(box.mayAsk(now: atLast))
    box.gate.heard(.fine, now: atLast)
    #expect(box.gate.state == .works && box.mayAsk(now: atLast) && box.mayAsk(now: atLast))
  }

  /// One picture without an answer, or a bad one, says nothing about the server.
  @Test func badPicturesAndSingleSilencesPauseNothing() {
    let box = Box()
    let now = Instant.seconds(100)
    for _ in 0..<5 {
      box.gate.heardNothing(now: now)
      box.gate.heardNothing(now: now)
      box.gate.heard(.noPicture, now: now)
    }
    #expect(box.gate.state == .works && box.mayAsk(now: now))
  }

  @Test func afterARefusalTheServerIsAskedOnceADayAndATripToAnotherNetworkChangesNothing() {
    let box = Box()
    let now = Instant.seconds(100)
    box.gate.heard(.refused(.notAllowed), now: now)
    box.gate.networkChanged()
    #expect(box.gate.state == .refuses(.notAllowed) && !box.mayAsk(now: now + .hours(23)))
    #expect(box.mayAsk(now: now + .hours(24)))
    box.gate.heardNothing(now: now + .hours(24))
    #expect(box.gate.state == .refuses(.notAllowed))
    // Trouble is another matter: on another network the server may answer.
    box.gate = MediaServerGate()
    box.gate.heard(.trouble(.busy), now: now)
    #expect(box.gate.state == .fails && !box.mayAsk(now: now))
    box.gate.networkChanged()
    #expect(box.mayAsk(now: now))
  }
}
