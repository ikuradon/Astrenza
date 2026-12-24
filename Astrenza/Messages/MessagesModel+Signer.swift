import DirectMessages
import SignerCore

/// Reading with a remote signer: `MessageBox` asks it about one message at a time and stops when it does not want to.
extension MessagesModel {
  /// Runs `work`, which opens what came, and says so when the signer takes a while about it.
  func whileSignerReads(_ work: () async -> (any Error)?) async {
    guard session.writer.signing == .remote else {
      _ = await work()
      signerNotice = nil
      return
    }
    let notice = Task {
      try? await Task.sleep(for: .milliseconds(500))
      if !Task.isCancelled { signerReads = true }
    }
    let failure = await work()
    notice.cancel()
    signerReads = false
    guard let box else { return }
    signerNotice =
      switch failure as? SignerFailure {
      case .unreachable: .unreachable
      case .notRunning: .notRunning
      default: SignerNotice(await box.reading)
      }
  }

  /// The user wants to read: the signer is asked again, also about what it said no to.
  func askSignerAgain() async {
    guard let box, (try? await box.askSignerAgain()) != nil else { return }
    // At once: this was a tap.
    (signerNotice, signerReads) = (nil, true)
    openWaiting()
  }
}
