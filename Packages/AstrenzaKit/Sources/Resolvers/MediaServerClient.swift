import AstrenzaCore
import Foundation
import HTTPFetch
import MediaServerCore
import RelayCore
import ResolverCore
import Synchronization

/// What asking a preview server takes: the way there and the clocks.
public struct MediaServerEnvironment: Sendable {
  /// Sends a request and returns the answer, whatever its status is, with the headers `MediaServerReply.headers` names.
  public var ask: @Sendable (MediaServerRequest, _ maximumSize: Int) async throws(HTTPSLoadError) -> HTTPSResource
  /// The phone's time, in Unix seconds.
  public var unixNow: @Sendable () -> Int64
  /// The monotonic clock (pauses).
  public var now: @Sendable () -> Instant

  public init(
    ask: @escaping @Sendable (MediaServerRequest, _ maximumSize: Int) async throws(HTTPSLoadError) -> HTTPSResource,
    unixNow: @escaping @Sendable () -> Int64, now: @escaping @Sendable () -> Instant
  ) {
    self.ask = ask
    self.unixNow = unixNow
    self.now = now
  }

  /// Over a loader of its own, which follows no redirect here. The server answers within 6 seconds, so silence is known
  /// after 8; a slow line may take longer for what comes then.
  public static func live(userAgent: String, meter: DataUseMeter? = nil) -> MediaServerEnvironment {
    let loader = PublicHTTPSLoader(
      userAgent: userAgent, timeout: 8, bodyTimeout: 20, meter: meter?.of(.previewServer))
    return MediaServerEnvironment(
      ask: { request, maximumSize throws(HTTPSLoadError) in
        try await loader.ask(
          request.url, headers: request.headers, json: request.body, reading: MediaServerReply.headers,
          maximumSize: maximumSize)
      },
      unixNow: { Int64(Date().timeIntervalSince1970) },
      now: { Instant(milliseconds: Int64(ProcessInfo.processInfo.systemUptime * 1000)) })
  }
}

/// What the server said when the settings asked it.
public enum MediaServerCheck: Hashable, Sendable {
  /// Whom it knows, whether they may use it and until when.
  case answered(MediaServerStatus)
  case refused(MediaServerRefusal)
  /// Whoever runs it has not finished setting it up; its own page says what is missing.
  case notSetUp
  /// No answer, or it is in trouble. Later may be better.
  case unavailable
  /// The address leads into a local network, where the app asks nobody.
  case notPublic
  /// Something else answers there.
  case notAPictureServer
}

/// Asks one preview server with one sign-in: it makes the passes, knows the server's time and leaves the server alone
/// after silence, trouble or a refusal. It has no way to an account's signer. Another sign-in is another client, so an
/// answer that comes late says nothing about the new one.
final class MediaServerClient: Sendable {
  enum Answer: Sendable {
    case copy(MediaServerCopy)
    /// Not from the server, for whatever reason.
    case failed
    /// The request is wrong and would be again.
    case refused
  }

  /// Whether a request may go out.
  private enum Admission {
    /// The server is left alone now.
    case no
    case yes
    /// As the one that finds out whether the trouble is over.
    case asTry
  }

  private struct State {
    var gate = MediaServerGate()
    var clock: MediaServerClock
    var pass: MediaServerPass?
    /// The picture it was asked for last, and at most how many bytes of it.
    var last: (picture: MediaServerPicture, maximumSize: Int)?
    var lastPage: MediaServerPage?
    /// The pages it could not read, and until when it says the same again.
    var unread: [MediaServerPage: Instant] = [:]
    /// Until when it is not asked about pictures ahead of them.
    var noFactsUntil: Instant?

    mutating func admission(insists: Bool, now: Instant) -> Admission {
      let isOpen = gate.isOpen
      guard gate.mayAsk(now: now, insists: insists) else { return .no }
      return isOpen ? .yes : .asTry
    }

    mutating func admission(of page: MediaServerPage, insists: Bool, now: Instant) -> Admission {
      if !insists, let until = unread[page], now < until { return .no }
      let admission = admission(insists: insists, now: now)
      if admission != .no { lastPage = page }
      return admission
    }

    mutating func cannotRead(_ page: MediaServerPage, for holds: Interval, now: Instant) {
      unread[page] = now + holds
      guard unread.count > 500 else { return }
      unread = unread.filter { now < $0.value }
      // All of them still hold: asking again costs little.
      if unread.count > 500 { unread = [:] }
    }
  }

  /// The most that is read of an answer in words.
  private static let maximumAnswer = 64 << 10

  let signIn: MediaServerSignIn
  private let environment: MediaServerEnvironment
  private let state: Mutex<State>
  /// Told when `serverState` may have changed.
  private let changed: @Sendable () -> Void

  init(
    _ signIn: MediaServerSignIn, clock: MediaServerClock = MediaServerClock(), environment: MediaServerEnvironment,
    changed: @escaping @Sendable () -> Void
  ) {
    self.signIn = signIn
    self.environment = environment
    self.changed = changed
    state = Mutex(State(clock: clock))
  }

  var serverState: MediaServerState { state.withLock { $0.gate.state } }

  var clock: MediaServerClock { state.withLock { $0.clock } }

  /// The server's time now, as far as it was heard.
  var serverNow: Int64 { clock.now(environment.unixNow()) }

  func networkChanged() { state.withLock { $0.gate.networkChanged() } }

  /// A small copy of a picture. Nobody is asked while the server is left alone.
  func copy(of picture: MediaServerPicture, maximumSize: Int, insists: Bool) async -> Answer {
    let admission = state.withLock { state in
      let admission = state.admission(insists: insists, now: environment.now())
      if admission != .no { state.last = (picture, maximumSize) }
      return admission
    }
    guard admission != .no else { return .failed }
    let answer = await answer(maximumSize: maximumSize) { .picture(picture, signIn.server, signedBy: $0) }
    switch answer {
    // Of this one picture, more came than it can need.
    case .failure(.tooLarge): heard(.noPicture)
    case .failure(let error): heard(error, isTry: admission == .asTry)
    case .success(let (resource, reply)):
      guard reply == .fine else {
        heard(reply)
        return reply == .wrongRequest ? .refused : .failed
      }
      if let copy = MediaServerCopy(bytes: resource.body, headers: resource.headers) {
        heard(.fine)
        return .copy(copy)
      }
      heard(.trouble(.other))
    }
    return .failed
  }

  /// What a linked page says of itself, read by the server. Nobody is asked while the server is left alone, nor for a
  /// page of which it said shortly before that it cannot read it, unless the user `insists`.
  func preview(of page: MediaServerPage, insists: Bool) async -> LinkPreviewLoader.Outcome {
    let admission = state.withLock { $0.admission(of: page, insists: insists, now: environment.now()) }
    guard admission != .no else { return .failed }
    let answer = await answer(maximumSize: Self.maximumAnswer) {
      .preview(page, signIn.server, languages: Locale.preferredLanguages, signedBy: $0)
    }
    switch answer {
    case .failure(let error): heard(error, to: .page, isTry: admission == .asTry)
    case .success(let (resource, reply)):
      guard reply == .fine else {
        heard(reply, to: .page)
        // An address it does not take, or an older server that reads no pages.
        if reply == .wrongRequest { cannotRead(page, for: .hours(1)) }
        return .failed
      }
      guard let said = MediaServerPreview(resource.body) else {
        heard(.trouble(.other), to: .page)
        return .failed
      }
      heard(.fine, to: .page)
      switch said.finding {
      case .card(let preview): return .read(preview)
      case .nothing: return .read(nil)
      case .notRead: cannotRead(page, for: said.holds)
      }
    }
    return .failed
  }

  private func cannotRead(_ page: MediaServerPage, for holds: Interval) {
    state.withLock { $0.cannotRead(page, for: holds, now: environment.now()) }
  }

  /// What the server knows of pictures ahead of them: asked only while all is well with it. What goes wrong with this
  /// question ends this question alone for a while; whether pictures come, they find out themselves.
  func facts(of pictures: MediaServerPictures) async -> [String: PictureFacts] {
    let mayAsk = state.withLock { $0.gate.isOpen && $0.noFactsUntil.map { environment.now() >= $0 } ?? true }
    guard mayAsk else { return [:] }
    let pause: Interval
    // Fifty addresses come back with it, and JSON can take six characters for one.
    switch await answer(maximumSize: 1 << 20, { .facts(of: pictures, signIn.server, signedBy: $0) }) {
    case .success(let (resource, .fine)):
      if let facts = pictures.facts(in: resource.body) { return facts }
      pause = .hours(1)
    // An older server, which cannot say.
    case .success((_, .wrongRequest)): pause = .hours(1)
    case .success((_, .limited(let wait))): pause = wait
    default: pause = .minutes(1)
    }
    if !Task.isCancelled { state.withLock { $0.noFactsUntil = environment.now() + pause } }
    return [:]
  }

  /// How much came through the server. Nil when it does not say; that says nothing about its pictures.
  func usage() async -> MediaServerUsage? {
    guard
      case .success(let (resource, .fine)) = await answer(
        maximumSize: Self.maximumAnswer, { .usage(signIn.server, signedBy: $0) })
    else { return nil }
    return MediaServerUsage(resource.body)
  }

  /// Asks for the last picture again, unless the server is left alone now: whether pictures still fail, only a picture
  /// says. Without one, as when all of them were on the device, for the last page, and without that for the status.
  func tryAgain() async {
    let (last, lastPage) = state.withLock { ($0.last, $0.lastPage) }
    if let last {
      _ = await copy(of: last.picture, maximumSize: last.maximumSize, insists: false)
    } else if let lastPage {
      _ = await preview(of: lastPage, insists: false)
    } else {
      _ = await check()
    }
  }

  /// Asks what the server says of this phone, also while pictures leave it alone. A good answer ends a silence and a
  /// refusal, but not what the server said for a picture or a page.
  func check() async -> MediaServerCheck {
    switch await answer(maximumSize: Self.maximumAnswer, { .status(signIn.server, signedBy: $0) }) {
    case .failure(let error):
      heard(error, to: .status)
      switch error {
      case .network, .timedOut: return .unavailable
      case .notAPublicHost: return .notPublic
      case .notHTTPS, .redirectRefused, .status, .tooLarge: return .notAPictureServer
      }
    case .success(let (resource, reply)):
      state.withLock { $0.clock.heard(date: resource.headers["date"], phone: environment.unixNow()) }
      guard reply == .fine else {
        heard(reply, to: .status)
        return Self.check(reply, status: resource.status)
      }
      guard let status = MediaServerStatus(resource.body) else {
        heard(.trouble(.other), to: .status)
        return .notAPictureServer
      }
      heard(status.isAllowed ? .fine : .refused(.notAllowed), to: .status)
      return .answered(status)
    }
  }

  private static func check(_ reply: MediaServerReply, status: Int) -> MediaServerCheck {
    switch reply {
    case .refused(let refusal): .refused(refusal)
    case .trouble(.notSetUp): .notSetUp
    case .limited, .trouble(.busy): .unavailable
    // The hosting company answers in the server's place while that is down.
    case .fine, .wrongRequest, .passEnded, .noPicture, .trouble(.other):
      status >= 500 ? .unavailable : .notAPictureServer
    }
  }

  // MARK: - One request

  private typealias Heard = (HTTPSResource, MediaServerReply)

  /// Sends a request with today's pass, and once more with a new one when the server says that the pass ended.
  private func answer(
    maximumSize: Int, _ request: ([String: String]) -> MediaServerRequest?
  ) async -> Result<Heard, HTTPSLoadError> {
    do throws(HTTPSLoadError) {
      let pass = pass()
      let first = try await send(request, pass, maximumSize)
      guard first.1 == .passEnded, let new = newPass(after: pass, date: first.0.headers["date"]) else {
        return .success(first)
      }
      return .success(try await send(request, new, maximumSize))
    } catch {
      return .failure(error)
    }
  }

  private func send(
    _ request: ([String: String]) -> MediaServerRequest?, _ pass: MediaServerPass?, _ maximumSize: Int
  ) async throws(HTTPSLoadError) -> Heard {
    guard let request = pass.flatMap({ request(signIn.headers($0)) }) else { throw .network }
    let resource = try await environment.ask(request, maximumSize)
    return (resource, MediaServerReply(status: resource.status, headers: resource.headers))
  }

  /// Signed by the phone's own key, once in half a day.
  private func pass() -> MediaServerPass? {
    state.withLock { state in
      let now = state.clock.now(environment.unixNow())
      if state.pass?.isDue(now: now) ?? true { state.pass = signIn.pass(now: now) }
      return state.pass
    }
  }

  /// One new pass for all requests that `old` failed.
  private func newPass(after old: MediaServerPass?, date: String?) -> MediaServerPass? {
    state.withLock { state in
      guard state.pass == old else { return state.pass }
      let phone = environment.unixNow()
      state.clock.heard(date: date, phone: phone)
      state.pass = signIn.pass(now: state.clock.now(phone))
      return state.pass
    }
  }

  private func heard(
    _ error: HTTPSLoadError, to question: MediaServerGate.Question = .picture, isTry: Bool = false
  ) {
    // The picture went by, or the list that asked was left: that is no silence of the server.
    guard !Task.isCancelled else {
      if isTry { state.withLock { $0.gate.tryWasStopped() } }
      return
    }
    switch error {
    case .network, .timedOut:
      state.withLock { $0.gate.heardNothing(now: environment.now()) }
      changed()
    case .notAPublicHost, .notHTTPS, .redirectRefused, .status, .tooLarge:
      heard(.trouble(.other), to: question)
    }
  }

  private func heard(_ reply: MediaServerReply, to question: MediaServerGate.Question = .picture) {
    state.withLock { $0.gate.heard(reply, to: question, now: environment.now()) }
    changed()
  }
}
