import Foundation
import Observation

@MainActor
@Observable
final class AppState {
    var isEnabled: Bool {
        didSet {
            if oldValue && !isEnabled { onDisable?() }
            else if !oldValue && isEnabled { onEnable?() }
        }
    }

    @ObservationIgnored var onDisable: (() -> Void)?
    @ObservationIgnored var onEnable: (() -> Void)?

    init(isEnabled: Bool = true) {
        self.isEnabled = isEnabled
    }
}
