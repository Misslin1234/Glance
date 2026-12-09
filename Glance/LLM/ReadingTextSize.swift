import CoreGraphics
import Foundation

struct ReadingTextSize: Equatable, Hashable, Codable, Sendable {
    static let minOffset = -2
    static let maxOffset = 8
    static let step = 1
    static let standard = ReadingTextSize(pointOffset: 0)
    static let allSteps: [ReadingTextSize] = (minOffset...maxOffset).map { ReadingTextSize(pointOffset: $0) }

    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    let pointOffset: Int

    init(pointOffset: Int) {
        self.pointOffset = min(max(pointOffset, Self.minOffset), Self.maxOffset)
    }

    var isStandard: Bool { pointOffset == 0 }
    var canDecrement: Bool { pointOffset > Self.minOffset }
    var canIncrement: Bool { pointOffset < Self.maxOffset }
    var decremented: ReadingTextSize { ReadingTextSize(pointOffset: pointOffset - Self.step) }
    var incremented: ReadingTextSize { ReadingTextSize(pointOffset: pointOffset + Self.step) }
    var cgFloatOffset: CGFloat { CGFloat(pointOffset) }
    var bodyPointSize: CGFloat { DesignTokens.Typography.bodyReading + cgFloatOffset }

    var formattedBodySize: String {
        String(format: "%.1f pt", locale: Self.posixLocale, Double(bodyPointSize))
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Int.self) {
            self.init(pointOffset: value)
            return
        }
        let legacy = try container.decode(String.self)
        switch legacy {
        case "small": self.init(pointOffset: -1)
        case "standard": self.init(pointOffset: 0)
        case "large": self.init(pointOffset: 2)
        default:
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported readingTextSize value: \(legacy)"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(pointOffset)
    }
}
