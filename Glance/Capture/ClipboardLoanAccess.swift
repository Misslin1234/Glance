import Foundation
import Observation

@MainActor
@Observable
final class ClipboardLoanAccess {
    enum Owner { case forcedCapture, replacement }
    struct Ticket: Equatable { fileprivate let id = UUID() }

    static let shared = ClipboardLoanAccess()
    private(set) var owner: Owner?
    private var ticket: Ticket?
    var isOccupied: Bool { owner != nil }
    var busyMessage: String? {
        switch owner {
        case .forcedCapture: "正在完成取词，请稍后重试"
        case .replacement: "正在完成上次替换，请稍后重试"
        case nil: nil
        }
    }

    func acquire(_ owner: Owner) -> Ticket? {
        guard ticket == nil else { return nil }
        let ticket = Ticket()
        self.ticket = ticket
        self.owner = owner
        return ticket
    }

    func release(_ ticket: Ticket) {
        guard self.ticket == ticket else { return }
        self.ticket = nil
        owner = nil
    }
}
