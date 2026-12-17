import Foundation

/// Local job state. The draft report becomes a visible result only after validation.
struct ResearchCheckpoint: Codable, Equatable {
    enum Phase: String, Codable {
        case queued, searching, checkingSources, completed, stopped, interrupted, failed

        var isActive: Bool {
            self == .queued || self == .searching || self == .checkingSources
        }

        var statusText: String {
            switch self {
            case .queued: return "Preparing research…"
            case .searching: return "Searching public sources…"
            case .checkingSources: return "Checking source links…"
            case .completed: return "Report ready"
            case .stopped: return "Research stopped"
            case .interrupted: return "Research interrupted"
            case .failed: return "Research needs attention"
            }
        }
    }

    let goal: String
    var phase: Phase
    // Earlier builds embedded the candidate in the checkpoint.
    var candidate: ResearchJob.Report? = nil

    var hasStoredEvidence: Bool? = nil
    var hasEvidence: Bool { hasStoredEvidence == true || candidate != nil }
    var revisedBrief: String? = nil
    var effectiveGoal: String { revisedBrief ?? goal }

    var isActive: Bool { phase.isActive }
    var canResume: Bool { phase == .interrupted || phase == .failed }
    var resumeTitle: String { hasEvidence ? "Finish report" : "Search again" }
}
