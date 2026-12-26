import Foundation
import Observation
import Pictures

/// Where the account's pictures go, and the address being typed (docs/spec.md, "Pictures in a post"). The settings hold
/// one for their page, so that going back loses nothing.
@MainActor @Observable
final class PictureServerModel {
  private(set) var choice: PictureServerChoice?
  /// Editing it clears a problem, which spoke of the one before.
  var address = "" {
    didSet { if address != oldValue { problem = nil } }
  }
  /// Why the address was not saved.
  private(set) var problem: String?
  /// No relay said whether the account has a list of its own.
  private(set) var isListUnknown = false
  @ObservationIgnored private let writer: AccountWriter

  init(writer: AccountWriter) { self.writer = writer }

  var isListed: Bool { if case .list = choice { true } else { false } }

  /// Something is lost by leaving. An emptied field is not: there is no address to save, and the saved one comes back.
  var isEdited: Bool {
    let typed = address.trimmingCharacters(in: .whitespaces)
    return !isListed && !typed.isEmpty && typed != choice?.server.name
  }

  /// What this device knows. An address that was typed and not saved stays.
  func open() async {
    choice = await writer.pictureServer()
    if !isEdited { revert() }
  }

  /// Asks the account's relays for a list of its own. One that is found counts, also over what is being typed.
  func findList() async {
    do throws(WriteProblem) {
      if case .list(let server) = try await writer.findPictureServer() { choice = .list(server) }
      isListUnknown = false
    } catch {
      isListUnknown = !Task.isCancelled
    }
  }

  func revert() {
    address = if case .device(let server) = choice { server.name } else { "" }
    problem = nil
  }

  /// Whether the address is the account's server now.
  func save() -> Bool {
    guard isEdited else { return false }
    guard let server = PictureServer(address) else {
      problem = String(
        localized:
          "Not a server's address. It looks like pictures.example.com; IP addresses and local names are refused."
      )
      return false
    }
    do { try writer.savePictureServer(server) } catch {
      problem = String(localized: "The address could not be saved.")
      return false
    }
    choice = .device(server)
    address = server.name
    return true
  }
}
