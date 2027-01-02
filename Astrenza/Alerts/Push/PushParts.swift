import Foundation
import HTTPFetch
import NostrKit
import PushCore
import PushStore
import RelayCore
import RelayPool
import UIKit

/// What push servers are used with (docs/spec.md, "Notifications"): what this build was made with, the records kept of
/// them, and the ways out. One for the whole app.
struct PushParts {
  /// Nil: this build cannot receive push, and nothing else here is used.
  let build: PushBuild?
  let records: any PushRecordStore
  /// What the app and its notification extension leave each other; nil: nothing is left.
  var folder: PushFolder?
  /// Nil: nobody answered.
  let ask: @Sendable (PushRequest) async -> PushAnswer?
  /// What a relay says of itself; nil when that cannot be read.
  let page: @Sendable (RelayURL) async -> RelayInformationDocument?
  /// Has iOS ask Apple for a device token. It comes by the app delegate, or never.
  let askDevice: @MainActor () -> Void
  /// How long something that iOS may hold back can take before the app says a word.
  var patience: Duration = .seconds(30)

  /// A build without push: nothing is kept, nobody is asked.
  static let none = PushParts(
    build: nil, records: InMemoryPushRecordStore(), ask: { _ in nil }, page: { _ in nil }, askDevice: {})

  @MainActor static let live: PushParts = {
    let setting = { (key: String) in Bundle.main.object(forInfoDictionaryKey: key) as? String }
    guard let build = PushBuild(environment: .ofThisApp, setting) else { return .none }
    let loader = PublicHTTPSLoader(
      userAgent: RelayPoolConfiguration(seed: 0).userAgent, timeout: 20, meter: DataUseMeter.app.of(.pushServers))
    return PushParts(
      build: build, records: KeychainPushRecordStore(group: setting("AstrenzaPushKeychainGroup")),
      folder: PushFolder(group: setting("AstrenzaAppGroup")),
      ask: { request in
        let call = HTTPSCall(request.method.rawValue, request.url, headers: request.headers, json: request.body)
        // An error names no address, and what went wrong on the way changes nothing for the user.
        let answer = try? await loader.call(
          call, reading: [PushAnswer.header], maximumSize: PushAnswer.maximumSize)
        return answer.map {
          PushAnswer(status: $0.status, body: $0.body, retryAfter: $0.headers[PushAnswer.header.lowercased()])
        }
      },
      page: { try? await RelayPages.app.fetch($0) },
      askDevice: { UIApplication.shared.registerForRemoteNotifications() })
  }()
}

extension PushEnvironment {
  /// As this app was signed: Apple's sandbox knows one that came from Xcode, and its production service one from the App
  /// Store or TestFlight, which has no profile inside.
  fileprivate static var ofThisApp: PushEnvironment? {
    #if targetEnvironment(simulator)
      .sandbox
    #else
      guard let profile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") else {
        return .production
      }
      return (try? Data(contentsOf: profile)).flatMap(PushEnvironment.init(profile:))
    #endif
  }
}

extension PushParts {
  /// At a launch: nothing of accounts that are not on this device any more, but what ends their registrations.
  func forgetOthers(than accounts: [PublicKey]) {
    records.forgetOthers(than: accounts)
    folder?.keepOnly(accounts)
  }
}

extension PushRecordStore {
  /// The Keychain outlives the app, so what an earlier installation left is found here, too: its servers still send.
  func forgetOthers(than accounts: [PublicKey]) {
    guard let records = try? records() else { return }
    for var record in records where record.hasOthers(than: accounts) {
      if record.keepOnly(accounts) { try? save(record) } else { try? remove(record.server) }
    }
  }
}
