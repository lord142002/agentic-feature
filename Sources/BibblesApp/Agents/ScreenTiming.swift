#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import Foundation

/// Timing only. Never stores request URLs, headers, content or screenshots.
/// Keep the same redirect policy as LocalBackend's provider session.
final class PlannerTransferMetrics: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    struct Sample: Equatable {
        var transport: Int
        var providerWait: Int
        init?(fetch: Date?, uploaded: Date?, firstByte: Date?, received: Date?) {
            guard let fetch, let uploaded, let firstByte, let received,
                  fetch <= uploaded, uploaded <= firstByte, firstByte <= received else { return nil }
            transport = Int(((uploaded.timeIntervalSince(fetch) + received.timeIntervalSince(firstByte)) * 1000).rounded())
            providerWait = Int((firstByte.timeIntervalSince(uploaded) * 1000).rounded())
        }
    }
    private let lock = NSLock()
    private var last: Sample?
    var sample: Sample? { lock.withLock { last } }

    func use(_ sample: Sample?) { lock.withLock { last = sample } }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let transaction = metrics.transactionMetrics.last else { return }
        let next = Sample(fetch: transaction.fetchStartDate, uploaded: transaction.requestEndDate,
                          firstByte: transaction.responseStartDate, received: transaction.responseEndDate)
        lock.withLock { last = next }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// One round, first input event only. Unobserved intervals stay absent.
/// The non-streaming endpoint includes network wait in its inference estimate.
@MainActor
final class ScreenTiming {
    static var now: Double { ProcessInfo.processInfo.systemUptime }
    private let start = ScreenTiming.now
    private var observed: Double?
    private var validated: Double?
    private var dispatched: Double?
    private(set) var responded: Double?
    let transfer = PlannerTransferMetrics()
    func observationReady() { if observed == nil { observed = Self.now } }
    func ready() { observationReady(); validated = Self.now }
    func sent() { if dispatched == nil { dispatched = Self.now } }
    func readBack() { if dispatched != nil && responded == nil { responded = Self.now } }

    func record(round: Int, route: String, dryRun: Bool, feedbackAt: Double? = nil) {
        var info: [String: Any] = ["round": round, "route": route, "readOnly": dryRun]
        func add(_ name: String, _ a: Double?, _ b: Double?) {
            if let a, let b, b >= a { info[name] = Int(((b - a) * 1000).rounded()) }
        }
        add("observationMs", start, observed)
        if let sample = transfer.sample {
            info["transportMs"] = sample.transport
            info["inferenceEstimateMs"] = sample.providerWait
        }
        add("dispatchMs", validated, dispatched)
        add("appResponseMs", dispatched, responded)
        add("feedbackMs", responded, feedbackAt)
        add("firstInputMs", start, dispatched)
        Diagnostics.log("screenTiming", info)
    }
}
#endif
