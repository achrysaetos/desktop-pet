import Foundation

struct CharacterPettingRecognizer: Sendable {
    private static let recognitionWindow: TimeInterval = 0.9
    private static let cooldown: TimeInterval = 2
    private static let requiredTravel = 40.0
    private static let requiredReversals = 3

    private var gestureStartedAt: TimeInterval?
    private var lastTimestamp: TimeInterval?
    private var lastPosition: Double?
    private var lastDirection: FloatingPointSign?
    private var totalTravel = 0.0
    private var reversalCount = 0
    private var cooldownUntil: TimeInterval?

    mutating func update(
        horizontalPosition: Double,
        timestamp: TimeInterval,
        isInside: Bool,
        isPressed: Bool
    ) -> Bool {
        guard horizontalPosition.isFinite, timestamp.isFinite else {
            resetGesture()
            return false
        }
        guard isInside, !isPressed else {
            resetGesture()
            return false
        }
        if let lastTimestamp, timestamp < lastTimestamp {
            resetGesture()
        }
        if let cooldownUntil, timestamp < cooldownUntil {
            resetGesture()
            return false
        }
        cooldownUntil = nil

        if let gestureStartedAt,
           timestamp - gestureStartedAt > Self.recognitionWindow {
            resetGesture()
        }

        guard let lastPosition else {
            startGesture(at: horizontalPosition, timestamp: timestamp)
            return false
        }

        let movement = horizontalPosition - lastPosition
        self.lastPosition = horizontalPosition
        lastTimestamp = timestamp
        guard movement != 0 else { return false }

        let direction = movement.sign
        totalTravel += abs(movement)
        if let lastDirection, direction != lastDirection {
            reversalCount += 1
        }
        lastDirection = direction

        guard reversalCount >= Self.requiredReversals,
              totalTravel >= Self.requiredTravel else {
            return false
        }

        cooldownUntil = timestamp + Self.cooldown
        resetGesture()
        return true
    }

    private mutating func startGesture(at position: Double, timestamp: TimeInterval) {
        gestureStartedAt = timestamp
        lastTimestamp = timestamp
        lastPosition = position
    }

    mutating func reset() {
        resetGesture()
    }

    private mutating func resetGesture() {
        gestureStartedAt = nil
        lastTimestamp = nil
        lastPosition = nil
        lastDirection = nil
        totalTravel = 0
        reversalCount = 0
    }
}

enum CharacterClickThroughPolicy: Sendable {
    static let duration: TimeInterval = 10 * 60

    static func deadline(startingAt date: Date) -> Date {
        date.addingTimeInterval(duration)
    }

    static func isActive(until deadline: Date?, at date: Date) -> Bool {
        guard let deadline else { return false }
        return date < deadline
    }
}

enum CharacterReduceMotionPolicy: Sendable {
    static func isEnabled(system: Bool, user: Bool) -> Bool {
        system || user
    }
}

enum CharacterAvatarSelectionPolicy: Sendable {
    static func shouldRestoreDurableAvatar(
        rejected: CharacterAvatar,
        requested: CharacterAvatar?,
        retainedActiveAvatar: Bool
    ) -> Bool {
        requested == rejected && !retainedActiveAvatar
    }
}

struct CharacterCommandSubmissionGeneration: Sendable {
    private var generation = 0

    mutating func issue() -> Int {
        generation &+= 1
        return generation
    }

    func isCurrent(_ candidate: Int) -> Bool {
        candidate == generation
    }

    mutating func invalidate() {
        generation &+= 1
    }
}

struct CharacterPointerInteractionResult: Equatable, Sendable {
    let attention: CharacterAttentionTarget
    let didPet: Bool
}

struct CharacterPointerInteractionPolicy: Sendable {
    private var pettingRecognizer = CharacterPettingRecognizer()

    mutating func notePress() {
        pettingRecognizer.reset()
    }

    mutating func update(
        mouseLocation: CGPoint,
        characterFrame: CGRect,
        timestamp: TimeInterval,
        isPressed: Bool,
        isActive: Bool
    ) -> CharacterPointerInteractionResult {
        guard isActive,
              mouseLocation.x.isFinite,
              mouseLocation.y.isFinite,
              characterFrame.minX.isFinite,
              characterFrame.minY.isFinite,
              characterFrame.width.isFinite,
              characterFrame.height.isFinite,
              characterFrame.width > 0,
              characterFrame.height > 0 else {
            _ = pettingRecognizer.update(
                horizontalPosition: 0,
                timestamp: timestamp,
                isInside: false,
                isPressed: isPressed
            )
            return CharacterPointerInteractionResult(
                attention: CharacterAttentionTarget(x: 0, y: 0, active: false),
                didPet: false
            )
        }

        let normalizedX = ((mouseLocation.x - characterFrame.midX)
            / (characterFrame.width / 2)).clamped(to: -1...1)
        let normalizedY = ((mouseLocation.y - characterFrame.midY)
            / (characterFrame.height / 2)).clamped(to: -1...1)
        let didPet = pettingRecognizer.update(
            horizontalPosition: Double(mouseLocation.x),
            timestamp: timestamp,
            isInside: characterFrame.contains(mouseLocation),
            isPressed: isPressed
        )
        return CharacterPointerInteractionResult(
            attention: CharacterAttentionTarget(
                x: Double(normalizedX),
                y: Double(normalizedY),
                active: true
            ),
            didPet: didPet
        )
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(range.upperBound, max(range.lowerBound, self))
    }
}
