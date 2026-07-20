import XCTest
@testable import DesktopPet

@MainActor
final class CharacterSettingsModelTests: XCTestCase {
    func testPublishedStateIncludesCompatibilityStateAndReducedMotionSuppression() {
        let model = CharacterSettingsModel()
        let state = CharacterSettingsState(
            avatar: .male,
            scale: .large,
            clickThrough: true,
            pausedAnimations: true,
            forceReducedMotion: true,
            dancing: true,
            effectiveReducedMotion: true,
            rendererStatus: .fallback,
            retryAvailable: true
        )

        model.publish(state)

        XCTAssertEqual(model.state, state)
        XCTAssertTrue(model.state.isDancingSuppressed)
        XCTAssertTrue(model.state.canRetry)
    }

    func testSettingsAndCompatibilityIntentsAreForwardedWithoutMutatingPublishedState() {
        let model = CharacterSettingsModel()
        let delegate = CharacterSettingsDelegateSpy()
        model.delegate = delegate

        model.selectAvatar(.male)
        model.selectScale(.large)
        model.setClickThrough(true)
        model.setPausedAnimations(true)
        model.setReducedMotion(true)
        model.setDancing(true)
        model.resetPosition()
        model.retryCharacter()

        XCTAssertEqual(
            delegate.intents,
            [
                .avatar(.male),
                .scale(.large),
                .clickThrough(true),
                .pausedAnimations(true),
                .reducedMotion(true),
                .dancing(true),
                .resetPosition,
                .retryCharacter,
            ]
        )
        XCTAssertEqual(model.state, .default)
    }

    func testDancingCompatibilityStateDoesNotChangeReservedV3SnapshotValue() {
        let snapshot = CharacterSnapshot(
            revision: 1,
            mode: .ready,
            isStreaming: false,
            hasActiveTool: false,
            reducedMotion: false,
            renderPolicy: .active,
            avatar: .female,
            scale: .medium
        )

        XCTAssertFalse(snapshot.dancing)
    }
}

@MainActor
private final class CharacterSettingsDelegateSpy: CharacterSettingsModelDelegate {
    private(set) var intents: [CharacterSettingsIntent] = []

    func characterSettingsModel(
        _ model: CharacterSettingsModel,
        didRequest intent: CharacterSettingsIntent
    ) {
        intents.append(intent)
    }
}
