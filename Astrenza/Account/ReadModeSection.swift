import RelayCore
import SwiftUI
import Sync

/// Where the account reads from: the relays of its follows, or its own and no other (docs/spec.md, "Relays and data").
/// What "My relays only" leaves out, and what it does not hold for, is said here before it is saved.
struct ReadModeSection: View {
  @Bindable var model: SettingsModel

  var body: some View {
    Section {
      Picker("Read from", selection: $model.draft.mode) {
        Text("Follows' relays").tag(SyncSettings.Mode.outbox)
        Text("My relays only").tag(SyncSettings.Mode.ownRelays)
      }
      .disabled(!model.canChooseMode)
      .task(id: Look(mode: model.draft.mode, account: model.session.state.discovery.account)) {
        if model.draft.mode == .ownRelays { model.session.lookForUnseenFollows() }
      }
      .accessibilityIdentifier("settings.mode")
    } footer: {
      VStack(alignment: .leading, spacing: 8) {
        switch model.draft.mode {
        case .outbox: Text("Reads each follow from the relays they publish to, within the relay budget.")
        case .ownRelays: ownRelays
        }
        if let problem = model.modeProblem {
          Text(problem).accessibilityIdentifier("settings.modeProblem")
        }
      }
    }
  }

  private struct Look: Equatable {
    let mode: SyncSettings.Mode
    let account: AccountSummary?
  }

  @ViewBuilder private var ownRelays: some View {
    Text(
      """
      Everything you read comes from your own read relays, and no other relay is asked. People who never publish to \
      yours are missing.
      """
    )
    .accessibilityIdentifier("settings.ownRelaysOnly")
    if let missing = model.missingPeople {
      Text(missing).accessibilityIdentifier("settings.missingPeople")
    }
    Text(
      """
      While this device does not know which relays you read from, the bootstrap relays are asked for your relay \
      list, and for nothing else.
      """)
    Text(
      """
      A search on relays goes to those the search screen names, and a timeline's search to those the timeline names.
      """)
    Text("Messages come from your message relays. A remote signer and a wallet are met on theirs.")
    Text(
      """
      Writing is not reading: a post goes to your write relays, and a reply, a reaction or a message also to where \
      its receiver reads. Before your profile, your follow list or a relay list changes, your write relays and the \
      index relays are asked for its newest version, and the bootstrap relays when yours are gone. Your lists of \
      people, and the server your pictures go to, are looked for on your write relays.
      """)
  }
}
