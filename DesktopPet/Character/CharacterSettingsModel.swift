import Combine
import Foundation

struct CharacterSettingsState: Equatable, Sendable {
    var avatar: CharacterAvatar
    var scale: CharacterScale
    var clickThrough: Bool
    var pausedAnimations: Bool
    var forceReducedMotion: Bool
    var dancing: Bool
    var effectiveReducedMotion: Bool
    var rendererStatus: CharacterWebViewHostStatus
    var retryAvailable: Bool

    static let `default` = CharacterSettingsState(
        avatar: .female,
        scale: .medium,
        clickThrough: false,
        pausedAnimations: false,
        forceReducedMotion: false,
        dancing: false,
        effectiveReducedMotion: false,
        rendererStatus: .loading,
        retryAvailable: false
    )

    var isDancingSuppressed: Bool {
        dancing && effectiveReducedMotion
    }

    var canRetry: Bool {
        rendererStatus == .fallback && retryAvailable
    }
}

enum CharacterSettingsIntent: Equatable, Sendable {
    case avatar(CharacterAvatar)
    case scale(CharacterScale)
    case clickThrough(Bool)
    case pausedAnimations(Bool)
    case reducedMotion(Bool)
    case dancing(Bool)
    case resetPosition
    case retryCharacter
}

@MainActor
protocol CharacterSettingsModelDelegate: AnyObject {
    func characterSettingsModel(
        _ model: CharacterSettingsModel,
        didRequest intent: CharacterSettingsIntent
    )
}

@MainActor
final class CharacterSettingsModel: ObservableObject {
    @Published private(set) var state: CharacterSettingsState
    weak var delegate: (any CharacterSettingsModelDelegate)?

    init(state: CharacterSettingsState = .default) {
        self.state = state
    }

    func publish(_ state: CharacterSettingsState) {
        guard self.state != state else { return }
        self.state = state
    }

    func selectAvatar(_ avatar: CharacterAvatar) {
        request(.avatar(avatar))
    }

    func selectScale(_ scale: CharacterScale) {
        request(.scale(scale))
    }

    func setClickThrough(_ enabled: Bool) {
        request(.clickThrough(enabled))
    }

    func setPausedAnimations(_ enabled: Bool) {
        request(.pausedAnimations(enabled))
    }

    func setReducedMotion(_ enabled: Bool) {
        request(.reducedMotion(enabled))
    }

    func setDancing(_ enabled: Bool) {
        request(.dancing(enabled))
    }

    func resetPosition() {
        request(.resetPosition)
    }

    func retryCharacter() {
        request(.retryCharacter)
    }

    private func request(_ intent: CharacterSettingsIntent) {
        delegate?.characterSettingsModel(self, didRequest: intent)
    }
}
