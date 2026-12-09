import Foundation

struct FirstTokenLatency: Equatable {
    private(set) var startedAt: ContinuousClock.Instant?
    private(set) var firstDeltaAt: ContinuousClock.Instant?

    mutating func start(at instant: ContinuousClock.Instant = .now) {
        startedAt = instant
        firstDeltaAt = nil
    }

    mutating func recordDelta(at instant: ContinuousClock.Instant = .now) {
        guard startedAt != nil, firstDeltaAt == nil else { return }
        firstDeltaAt = instant
    }

    var milliseconds: Int? {
        guard let startedAt, let firstDeltaAt else { return nil }
        return Int(startedAt.duration(to: firstDeltaAt).milliseconds.rounded())
    }
}
