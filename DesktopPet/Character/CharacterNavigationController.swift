import Combine

struct CharacterNavigationRequest: Equatable, Sendable {
    let sequence: Int
    let target: CharacterSpeechTarget
}

@MainActor
final class CharacterNavigationController: ObservableObject {
    @Published private(set) var request: CharacterNavigationRequest?

    private var sequence = 0

    func navigate(to target: CharacterSpeechTarget) {
        sequence &+= 1
        request = CharacterNavigationRequest(sequence: sequence, target: target)
    }
}
