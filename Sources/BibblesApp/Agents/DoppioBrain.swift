#if BIBBLES_DEVELOPER
import Foundation

/// Resolve the user's choice once per task, including all its tool calls and drawing repairs.
enum DoppioBrain: String, CaseIterable {
    case haiku, sonnet

    static let key = "doppio.taskBrain"
    static var selected: Self {
        UserDefaults.standard.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .haiku
    }

    var model: ModelChoice {
        switch self {
        case .haiku: return ModelCatalog.haiku55
        case .sonnet: return ModelCatalog.sonnet56
        }
    }
}
#endif
