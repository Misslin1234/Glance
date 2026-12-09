import AppKit
import CoreGraphics

struct WindowCandidate: Equatable, Sendable {
    var frame: CGRect
    var ownerPID: pid_t = 0
    var layer: Int = 0
    var alpha: CGFloat = 1
    var isOnScreen: Bool = true
    var ownerName: String? = nil

    static func fromQuartzWindowInfo(_ info: [[String: Any]], primaryScreenHeight: CGFloat) -> [WindowCandidate] {
        guard primaryScreenHeight.isFinite, primaryScreenHeight > 0 else { return [] }
        return info.compactMap { entry in
            guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let quartz = CGRect(dictionaryRepresentation: boundsDict),
                  RegionClamp.isFinite(quartz) else { return nil }
            return WindowCandidate(
                frame: CGRect(x: quartz.minX, y: primaryScreenHeight - quartz.maxY, width: quartz.width, height: quartz.height),
                ownerPID: (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0,
                layer: (entry[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0,
                alpha: CGFloat((entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0),
                isOnScreen: (entry[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? true,
                ownerName: entry[kCGWindowOwnerName as String] as? String
            )
        }
    }
}

enum RegionClamp {
    static func isFinite(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite && rect.origin.x.isFinite && rect.origin.y.isFinite
            && rect.size.width.isFinite && rect.size.height.isFinite
            && rect.maxX.isFinite && rect.maxY.isFinite
    }

    static func isMeaningful(_ selection: CGRect, minimum: CGFloat) -> Bool {
        isFinite(selection) && selection.width >= minimum && selection.height >= minimum
    }

    static func contains(_ container: CGRect, rect: CGRect, tolerance: CGFloat = 0.5) -> Bool {
        guard isFinite(container), isFinite(rect) else { return false }
        return rect.minX >= container.minX - tolerance
            && rect.minY >= container.minY - tolerance
            && rect.maxX <= container.maxX + tolerance
            && rect.maxY <= container.maxY + tolerance
    }

    static func windowCandidates(
        from candidates: [WindowCandidate],
        in screen: CGRect,
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        minimum: CGFloat = 6
    ) -> [CGRect] {
        guard isFinite(screen) else { return [] }
        var normal: [CGRect] = []
        var background: [CGRect] = []
        for candidate in candidates {
            guard candidate.isOnScreen, candidate.layer == 0,
                  candidate.alpha.isFinite, candidate.alpha > 0,
                  excludingPID == 0 || candidate.ownerPID != excludingPID,
                  candidate.ownerName != "Window Server", candidate.ownerName != "Dock",
                  !isDockProcess(pid: candidate.ownerPID),
                  isFinite(candidate.frame) else { continue }
            let clipped = candidate.frame.intersection(screen)
            guard isMeaningful(clipped, minimum: minimum) else { continue }
            if clipped == screen { background.append(clipped) } else { normal.append(clipped) }
        }
        return normal + background
    }

    private static func isDockProcess(pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.dock"
    }

    static func translatedSelection(_ selection: CGRect, by delta: CGVector, within boundary: CGRect) -> CGRect {
        guard isFinite(selection), isFinite(boundary),
              delta.dx.isFinite, delta.dy.isFinite,
              boundary.width > 0, boundary.height > 0 else { return selection }
        let width = min(selection.width, boundary.width)
        let height = min(selection.height, boundary.height)
        return CGRect(
            x: min(max(selection.minX + delta.dx, boundary.minX), boundary.maxX - width),
            y: min(max(selection.minY + delta.dy, boundary.minY), boundary.maxY - height),
            width: width,
            height: height
        )
    }
}
