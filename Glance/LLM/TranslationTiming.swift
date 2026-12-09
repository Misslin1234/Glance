import Foundation
import os

private let translationTimingLog = Logger(subsystem: "dev.lin.Glance", category: "translation-timing")

enum TranslationTimingStage: String, Equatable, Sendable {
    case cacheHit = "cache-hit"
    case localDictionary = "local-dictionary"
    case localRecognition = "local-recognition"
    case systemTranslation = "system-translation"
    case cloudFirstToken = "cloud-first-token"
}

struct TranslationTimingSample: Equatable, Sendable {
    let stage: TranslationTimingStage
    let durationMilliseconds: Double
}

enum TranslationTiming {
    static func record(
        stage: TranslationTimingStage,
        durationMilliseconds: Double,
        emit: (TranslationTimingSample) -> Void = { sample in
            translationTimingLog.info("stage=\(sample.stage.rawValue, privacy: .public) duration_ms=\(sample.durationMilliseconds, format: .fixed(precision: 1))")
        }
    ) {
        let rounded = (max(0, durationMilliseconds) * 10).rounded() / 10
        emit(TranslationTimingSample(stage: stage, durationMilliseconds: rounded))
    }

    static func record(stage: TranslationTimingStage, elapsed: Duration, emit: (TranslationTimingSample) -> Void = { sample in
        translationTimingLog.info("stage=\(sample.stage.rawValue, privacy: .public) duration_ms=\(sample.durationMilliseconds, format: .fixed(precision: 1))")
    }) {
        record(stage: stage, durationMilliseconds: elapsed.milliseconds, emit: emit)
    }
}
