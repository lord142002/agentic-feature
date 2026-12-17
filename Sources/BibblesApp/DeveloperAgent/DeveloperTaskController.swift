import Foundation

/// Serializes authority for a single task. An adapter can cancel its own work
/// cooperatively, but only a current ticket can publish a result.
struct DeveloperTaskController<Proposal> {
    struct Ticket: Equatable {
        fileprivate let generation: UUID
        fileprivate let resource: URL
    }

    enum State {
        case idle
        case running(Ticket)
        case review(Ticket, Proposal)
        case privatePause(URL)
    }

    enum ResumeResult: Equatable {
        case resumed
        case stillPrivate
        case inactive
    }

    private(set) var state: State = .idle

    var isRunning: Bool {
        if case .running = state { return true }
        return false
    }

    var isPrivate: Bool {
        if case .privatePause = state { return true }
        return false
    }

    var proposal: Proposal? {
        if case let .review(_, proposal) = state { return proposal }
        return nil
    }

    mutating func begin(in resource: URL) -> Ticket? {
        guard !isPrivate, !isRunning else { return nil }
        let ticket = Ticket(generation: UUID(), resource: resource)
        state = .running(ticket)
        return ticket
    }

    func permitsResult(for ticket: Ticket, in resource: URL) -> Bool {
        guard case let .running(current) = state else { return false }
        return current == ticket && ticket.resource == resource
    }

    @discardableResult
    mutating func complete(_ proposal: Proposal?, for ticket: Ticket, in resource: URL) -> Bool {
        guard permitsResult(for: ticket, in: resource) else { return false }
        if let proposal {
            state = .review(ticket, proposal)
        } else {
            state = .idle
        }
        return true
    }

    /// A reviewed mutation can be attempted once. The document store still
    /// checks the expected revision and its saved baseline before updating.
    mutating func takeProposal(in resource: URL) -> Proposal? {
        guard case let .review(ticket, proposal) = state, ticket.resource == resource else { return nil }
        state = .idle
        return proposal
    }

    mutating func stop() {
        if !isPrivate { state = .idle }
    }

    mutating func enterPrivatePause(in resource: URL) {
        state = .privatePause(resource)
    }

    mutating func resume(in resource: URL, check: () -> Bool) -> ResumeResult {
        guard case let .privatePause(expectedResource) = state else { return .inactive }
        guard resource == expectedResource, check() else { return .stillPrivate }
        state = .idle
        return .resumed
    }

    /// A revoked project must be selected and authorized again.
    mutating func revokeScope() {
        state = .idle
    }
}
