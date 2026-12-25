import Foundation
import RelayCore
import Synchronization

/// The session delegate that refuses every redirect: it answers each with no request, so the session never follows
/// it and hands back the redirect response, which the load then fails. It counts the redirects it refused, and tells the
/// loader's meter what each load took, the heads included, also of one that failed or was cut off.
package final class RedirectRefusal: NSObject, URLSessionTaskDelegate, Sendable {
  private let count = Mutex(0)
  private let meter: SourceMeter?

  init(meter: SourceMeter? = nil) { self.meter = meter }

  package var refused: Int { count.withLock { $0 } }

  package func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest
  ) async -> URLRequest? {
    count.withLock { $0 += 1 }
    return nil
  }

  package func urlSession(
    _ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics
  ) {
    guard let meter else { return }
    for load in metrics.transactionMetrics {
      meter.count(
        down: load.countOfResponseHeaderBytesReceived + load.countOfResponseBodyBytesReceived,
        up: load.countOfRequestHeaderBytesSent + load.countOfRequestBodyBytesSent,
        on: load.isCellular ? .mobile : .wifi)
    }
  }
}
