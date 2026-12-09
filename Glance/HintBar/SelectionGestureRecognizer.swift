import CoreGraphics
import Foundation

enum MouseGestureEvent: Equatable {
    case leftDown(at: CGPoint, clickCount: Int, shiftModified: Bool)
    case leftUp(at: CGPoint)
    case confirmTimeout
}

enum SelectionGesture: Equatable {
    case dragSelect(from: CGPoint, to: CGPoint)
    case click(count: Int, at: CGPoint)
}

struct SelectionGestureRecognizer {
    enum Output: Equatable {
        case tentativeDoubleClick(at: CGPoint)
        case confirmed(SelectionGesture)
    }

    struct PendingClick: Equatable {
        var count: Int
        var at: CGPoint
        var shift: Bool
    }

    let dragDistanceThreshold: CGFloat = 12

    private(set) var pending: PendingClick?
    private var dragStart: CGPoint?

    var awaitsConfirmTimeout: Bool {
        dragStart == nil && pending?.shift == false && pending?.count == 2
    }

    mutating func reset() {
        pending = nil
        dragStart = nil
    }

    @discardableResult
    mutating func handle(_ event: MouseGestureEvent) -> Output? {
        switch event {
        case .leftDown(let at, let clickCount, let shiftModified):
            dragStart = at
            pending = (shiftModified || clickCount >= 2)
                ? PendingClick(count: max(clickCount, 1), at: at, shift: shiftModified)
                : nil
            return nil

        case .leftUp(let at):
            guard let start = dragStart else { return nil }
            dragStart = nil
            if hypot(at.x - start.x, at.y - start.y) >= dragDistanceThreshold {
                pending = nil
                return .confirmed(.dragSelect(from: start, to: at))
            }
            guard let waiting = pending else { return nil }
            if waiting.shift || waiting.count >= 3 {
                pending = nil
                return .confirmed(.click(count: waiting.count, at: waiting.at))
            }
            return .tentativeDoubleClick(at: waiting.at)

        case .confirmTimeout:
            guard dragStart == nil, let waiting = pending, !waiting.shift else { return nil }
            pending = nil
            return .confirmed(.click(count: waiting.count, at: waiting.at))
        }
    }
}
