import Foundation
import XCTest
@testable import DesktopPet

final class CharacterInteractionPolicyTests: XCTestCase {
    func testPettingRequiresThreeReversalsAndFortyPointsWithinWindow() {
        var recognizer = CharacterPettingRecognizer()

        XCTAssertFalse(sample(&recognizer, x: 0, time: 0))
        XCTAssertFalse(sample(&recognizer, x: 12, time: 0.1))
        XCTAssertFalse(sample(&recognizer, x: 2, time: 0.2))
        XCTAssertFalse(sample(&recognizer, x: 14, time: 0.3))
        XCTAssertTrue(sample(&recognizer, x: 4, time: 0.4))
    }

    func testPettingRejectsInsufficientTravelOrReversals() {
        var shortStroke = CharacterPettingRecognizer()
        XCTAssertFalse(sample(&shortStroke, x: 0, time: 0))
        XCTAssertFalse(sample(&shortStroke, x: 5, time: 0.1))
        XCTAssertFalse(sample(&shortStroke, x: 0, time: 0.2))
        XCTAssertFalse(sample(&shortStroke, x: 5, time: 0.3))
        XCTAssertFalse(sample(&shortStroke, x: 0, time: 0.4))

        var twoReversals = CharacterPettingRecognizer()
        XCTAssertFalse(sample(&twoReversals, x: 0, time: 0))
        XCTAssertFalse(sample(&twoReversals, x: 20, time: 0.1))
        XCTAssertFalse(sample(&twoReversals, x: 0, time: 0.2))
        XCTAssertFalse(sample(&twoReversals, x: 20, time: 0.3))
    }

    func testPettingIncludesExactTravelAndTimeBoundaries() {
        var recognizer = CharacterPettingRecognizer()

        XCTAssertFalse(sample(&recognizer, x: 0, time: 0))
        XCTAssertFalse(sample(&recognizer, x: 10, time: 0.2))
        XCTAssertFalse(sample(&recognizer, x: 0, time: 0.4))
        XCTAssertFalse(sample(&recognizer, x: 10, time: 0.6))
        XCTAssertTrue(sample(&recognizer, x: 0, time: 0.9))
    }

    func testPressedOutsideAndStaleSamplesResetPettingProgress() {
        for invalidSample in [
            (inside: true, pressed: true, time: 0.25),
            (inside: false, pressed: false, time: 0.25),
            (inside: true, pressed: false, time: 1.01),
        ] {
            var recognizer = CharacterPettingRecognizer()
            XCTAssertFalse(sample(&recognizer, x: 0, time: 0))
            XCTAssertFalse(sample(&recognizer, x: 15, time: 0.1))
            XCTAssertFalse(sample(&recognizer, x: 0, time: 0.2))
            XCTAssertFalse(
                sample(
                    &recognizer,
                    x: 0,
                    time: invalidSample.time,
                    inside: invalidSample.inside,
                    pressed: invalidSample.pressed
                )
            )
            XCTAssertFalse(sample(&recognizer, x: 15, time: invalidSample.time + 0.1))
            XCTAssertFalse(sample(&recognizer, x: 0, time: invalidSample.time + 0.2))
        }
    }

    func testPettingUsesTwoSecondCooldown() {
        var recognizer = CharacterPettingRecognizer()
        XCTAssertTrue(recognizeStroke(&recognizer, startingAt: 0))

        XCTAssertFalse(sample(&recognizer, x: 0, time: 0.5))
        XCTAssertFalse(sample(&recognizer, x: 20, time: 0.6))
        XCTAssertFalse(sample(&recognizer, x: 0, time: 0.7))
        XCTAssertFalse(sample(&recognizer, x: 20, time: 0.8))
        XCTAssertFalse(sample(&recognizer, x: 0, time: 0.9))

        XCTAssertTrue(recognizeStroke(&recognizer, startingAt: 2.4))
    }

    func testClickThroughDeadlineIsTenMinutesAndExpiresAtBoundary() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        let deadline = CharacterClickThroughPolicy.deadline(startingAt: start)

        XCTAssertEqual(deadline, start.addingTimeInterval(10 * 60))
        XCTAssertTrue(
            CharacterClickThroughPolicy.isActive(
                until: deadline,
                at: deadline.addingTimeInterval(-0.001)
            )
        )
        XCTAssertFalse(CharacterClickThroughPolicy.isActive(until: deadline, at: deadline))
        XCTAssertFalse(CharacterClickThroughPolicy.isActive(until: nil, at: start))
    }

    func testPointerSamplingNormalizesAndClampsCursorToCharacterFrame() {
        var policy = CharacterPointerInteractionPolicy()
        let frame = CGRect(x: 100, y: 200, width: 200, height: 300)

        let center = policy.update(
            mouseLocation: CGPoint(x: 200, y: 350),
            characterFrame: frame,
            timestamp: 0,
            isPressed: false,
            isActive: true
        )
        XCTAssertEqual(center.attention, CharacterAttentionTarget(x: 0, y: 0, active: true))

        let clamped = policy.update(
            mouseLocation: CGPoint(x: 500, y: 0),
            characterFrame: frame,
            timestamp: 0.1,
            isPressed: false,
            isActive: true
        )
        XCTAssertEqual(clamped.attention, CharacterAttentionTarget(x: 1, y: -1, active: true))
        XCTAssertFalse(clamped.didPet)
    }

    func testInactivePointerSamplingResetsPettingAndDisablesAttention() {
        var policy = CharacterPointerInteractionPolicy()
        let frame = CGRect(x: 0, y: 0, width: 240, height: 360)

        _ = policy.update(
            mouseLocation: CGPoint(x: 0, y: 100),
            characterFrame: frame,
            timestamp: 0,
            isPressed: false,
            isActive: true
        )
        _ = policy.update(
            mouseLocation: CGPoint(x: 20, y: 100),
            characterFrame: frame,
            timestamp: 0.1,
            isPressed: false,
            isActive: true
        )
        let inactive = policy.update(
            mouseLocation: CGPoint(x: 0, y: 100),
            characterFrame: frame,
            timestamp: 0.2,
            isPressed: false,
            isActive: false
        )
        XCTAssertEqual(inactive.attention, CharacterAttentionTarget(x: 0, y: 0, active: false))
        XCTAssertFalse(inactive.didPet)

        for (index, x) in [20.0, 0, 20].enumerated() {
            let sample = policy.update(
                mouseLocation: CGPoint(x: x, y: 100),
                characterFrame: frame,
                timestamp: 0.3 + Double(index) * 0.1,
                isPressed: false,
                isActive: true
            )
            XCTAssertFalse(sample.didPet)
        }
    }

    func testReduceMotionCombinesSystemRequirementAndUserPreference() {
        XCTAssertFalse(CharacterReduceMotionPolicy.isEnabled(system: false, user: false))
        XCTAssertTrue(CharacterReduceMotionPolicy.isEnabled(system: true, user: false))
        XCTAssertTrue(CharacterReduceMotionPolicy.isEnabled(system: false, user: true))
        XCTAssertTrue(CharacterReduceMotionPolicy.isEnabled(system: true, user: true))
    }

    func testPointerPressBetweenSamplesResetsHoverStroke() {
        var policy = CharacterPointerInteractionPolicy()
        let frame = CGRect(x: 0, y: 0, width: 240, height: 360)

        for (time, x) in [(0.0, 0.0), (0.1, 15.0), (0.2, 0.0)] {
            XCTAssertFalse(policy.update(
                mouseLocation: CGPoint(x: x, y: 100),
                characterFrame: frame,
                timestamp: time,
                isPressed: false,
                isActive: true
            ).didPet)
        }

        // The press and release both occur between 15 Hz pointer samples.
        policy.notePress()

        for (time, x) in [(0.3, 15.0), (0.4, 0.0), (0.5, 15.0)] {
            XCTAssertFalse(policy.update(
                mouseLocation: CGPoint(x: x, y: 100),
                characterFrame: frame,
                timestamp: time,
                isPressed: false,
                isActive: true
            ).didPet)
        }
    }

    func testRejectedCurrentAvatarWithoutActiveRendererRestoresDurableSelection() {
        XCTAssertTrue(CharacterAvatarSelectionPolicy.shouldRestoreDurableAvatar(
            rejected: .male,
            requested: .male,
            retainedActiveAvatar: false
        ))
        XCTAssertFalse(CharacterAvatarSelectionPolicy.shouldRestoreDurableAvatar(
            rejected: .male,
            requested: .female,
            retainedActiveAvatar: false
        ))
        XCTAssertFalse(CharacterAvatarSelectionPolicy.shouldRestoreDurableAvatar(
            rejected: .male,
            requested: .male,
            retainedActiveAvatar: true
        ))
    }

    func testCommandSubmissionGenerationRejectsReversedAndInvalidatedWork() {
        var generation = CharacterCommandSubmissionGeneration()
        let oldest = generation.issue()
        let newest = generation.issue()

        XCTAssertFalse(generation.isCurrent(oldest))
        XCTAssertTrue(generation.isCurrent(newest))

        generation.invalidate()

        XCTAssertFalse(generation.isCurrent(newest))
    }

    private func recognizeStroke(
        _ recognizer: inout CharacterPettingRecognizer,
        startingAt start: TimeInterval
    ) -> Bool {
        XCTAssertFalse(sample(&recognizer, x: 0, time: start))
        XCTAssertFalse(sample(&recognizer, x: 12, time: start + 0.1))
        XCTAssertFalse(sample(&recognizer, x: 2, time: start + 0.2))
        XCTAssertFalse(sample(&recognizer, x: 14, time: start + 0.3))
        return sample(&recognizer, x: 4, time: start + 0.4)
    }

    private func sample(
        _ recognizer: inout CharacterPettingRecognizer,
        x: Double,
        time: TimeInterval,
        inside: Bool = true,
        pressed: Bool = false
    ) -> Bool {
        recognizer.update(
            horizontalPosition: x,
            timestamp: time,
            isInside: inside,
            isPressed: pressed
        )
    }
}
