import Foundation

@MainActor
final class IntentArbiter {
    enum TransactionKind: Hashable, CaseIterable, Sendable {
        case hotkeyCapture, screenshotCapture, verification
    }

    enum ArrivingIntent: Equatable, CaseIterable {
        case hotkeyCapture, verifiedPresent, screenshotCapture, inputTranslation, verification
    }

    enum TransactionNature: Equatable {
        case mustComplete, teardownable, discardable
    }

    struct Token: Equatable, Sendable {
        let kind: TransactionKind
        fileprivate let id: UUID
    }

    private struct Occupancy {
        let token: Token
        var teardown: (() -> Void)?
    }

    private var current: [TransactionKind: Token] = [:]
    private var occupied: [TransactionKind: Occupancy] = [:]
    var onInvalidateVerification: ((ArrivingIntent) -> Void)?

    static func invalidates(arriving: ArrivingIntent, target: TransactionKind) -> Bool {
        switch (arriving, target) {
        case (.hotkeyCapture, .hotkeyCapture), (.verification, .hotkeyCapture), (.verification, .screenshotCapture):
            false
        default:
            true
        }
    }

    func begin(_ kind: TransactionKind, nature: TransactionNature = .discardable) -> Token {
        let token = Token(kind: kind, id: UUID())
        current[kind] = token
        occupied[kind] = Occupancy(token: token)
        return token
    }

    func armTeardown(_ token: Token, _ teardown: @escaping () -> Void) {
        guard occupied[token.kind]?.token == token else { return }
        occupied[token.kind]?.teardown = teardown
    }

    func settle(_ token: Token) {
        guard occupied[token.kind]?.token == token else { return }
        occupied[token.kind] = nil
    }

    func isCurrent(_ token: Token) -> Bool { current[token.kind] == token }
    func isOccupied(_ kind: TransactionKind) -> Bool { occupied[kind] != nil }

    @discardableResult
    func arbitrate(_ intent: ArrivingIntent) -> Bool {
        guard intent != .hotkeyCapture || occupied[.hotkeyCapture] == nil else { return false }
        for kind in TransactionKind.allCases where Self.invalidates(arriving: intent, target: kind) {
            invalidate(kind)
        }
        if intent != .verification, Self.invalidates(arriving: intent, target: .verification) {
            onInvalidateVerification?(intent)
        }
        return true
    }

    func invalidate(_ kind: TransactionKind) {
        current[kind] = nil
        let teardown = occupied[kind]?.teardown
        occupied[kind]?.teardown = nil
        teardown?()
    }
}
