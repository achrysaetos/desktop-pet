import AppKit

enum CompanionAttachment: Equatable, Sendable {
    case right
    case left
}

struct CompanionLayout: Equatable, Sendable {
    let characterFrame: NSRect
    let controlsFrame: NSRect
    let attachment: CompanionAttachment
}

enum CompanionGeometry {
    static let controlsSize = NSSize(width: 376, height: 640)
    static let attachmentGap: CGFloat = 8

    static func characterSize(for size: CharacterSize) -> NSSize {
        switch size {
        case .small:
            NSSize(width: 192, height: 288)
        case .medium:
            NSSize(width: 240, height: 360)
        case .large:
            NSSize(width: 288, height: 432)
        }
    }

    static func restoredCharacterFrame(
        savedOrigin: NSPoint?,
        size: CharacterSize,
        visibleFrames: [NSRect],
        fallbackVisibleFrame: NSRect
    ) -> NSRect {
        let characterSize = characterSize(for: size)
        let origin = savedOrigin ?? NSPoint(
            x: fallbackVisibleFrame.maxX - characterSize.width - 24,
            y: fallbackVisibleFrame.maxY - characterSize.height - 48
        )
        let proposed = NSRect(origin: origin, size: characterSize)
        let selected = selectedVisibleFrame(
            for: proposed,
            visibleFrames: visibleFrames,
            fallback: fallbackVisibleFrame
        )
        return clamp(proposed, to: selected)
    }

    static func resizedCharacterFrame(
        _ frame: NSRect,
        to size: CharacterSize,
        visibleFrames: [NSRect],
        fallbackVisibleFrame: NSRect
    ) -> NSRect {
        let newSize = characterSize(for: size)
        let proposed = NSRect(
            x: frame.midX - newSize.width / 2,
            y: frame.midY - newSize.height / 2,
            width: newSize.width,
            height: newSize.height
        )
        let selected = selectedVisibleFrame(
            for: proposed,
            visibleFrames: visibleFrames,
            fallback: fallbackVisibleFrame
        )
        return clamp(proposed, to: selected)
    }

    static func translatedCharacterFrame(
        _ frame: NSRect,
        by translation: NSSize,
        visibleFrames: [NSRect],
        fallbackVisibleFrame: NSRect
    ) -> NSRect {
        let proposed = frame.offsetBy(dx: translation.width, dy: translation.height)
        let selected = selectedVisibleFrame(
            for: proposed,
            visibleFrames: visibleFrames,
            fallback: fallbackVisibleFrame
        )
        return clamp(proposed, to: selected)
    }

    static func clampedCharacterFrame(
        _ frame: NSRect,
        visibleFrames: [NSRect],
        fallbackVisibleFrame: NSRect
    ) -> NSRect {
        let selected = selectedVisibleFrame(
            for: frame,
            visibleFrames: visibleFrames,
            fallback: fallbackVisibleFrame
        )
        return clamp(frame, to: selected)
    }

    static func attachedLayout(
        characterFrame: NSRect,
        visibleFrames: [NSRect],
        fallbackVisibleFrame: NSRect
    ) -> CompanionLayout {
        let selected = selectedVisibleFrame(
            for: characterFrame,
            visibleFrames: visibleFrames,
            fallback: fallbackVisibleFrame
        )
        let character = clamp(characterFrame, to: selected)
        let rightX = character.maxX + attachmentGap
        let attachment: CompanionAttachment = rightX + controlsSize.width <= selected.maxX
            ? .right
            : .left
        let controlsX = attachment == .right
            ? rightX
            : character.minX - attachmentGap - controlsSize.width
        let proposedControls = NSRect(
            x: controlsX,
            y: character.maxY - controlsSize.height,
            width: controlsSize.width,
            height: controlsSize.height
        )
        return CompanionLayout(
            characterFrame: character,
            controlsFrame: clamp(proposedControls, to: selected),
            attachment: attachment
        )
    }

    static func selectedVisibleFrame(
        for frame: NSRect,
        visibleFrames: [NSRect],
        fallback: NSRect
    ) -> NSRect {
        guard !visibleFrames.isEmpty else { return fallback }
        let center = NSPoint(x: frame.midX, y: frame.midY)
        if let containing = visibleFrames.first(where: { $0.contains(center) }) {
            return containing
        }

        let intersections = visibleFrames.map { visibleFrame in
            (visibleFrame, intersectionArea(frame, visibleFrame))
        }
        if let intersecting = intersections.max(by: { $0.1 < $1.1 }), intersecting.1 > 0 {
            return intersecting.0
        }

        return visibleFrames.min {
            squaredDistance(from: center, to: $0) < squaredDistance(from: center, to: $1)
        } ?? fallback
    }

    private static func clamp(_ frame: NSRect, to visibleFrame: NSRect) -> NSRect {
        NSRect(
            x: clampedOrigin(
                frame.minX,
                minimum: visibleFrame.minX,
                maximum: visibleFrame.maxX - frame.width
            ),
            y: clampedOrigin(
                frame.minY,
                minimum: visibleFrame.minY,
                maximum: visibleFrame.maxY - frame.height
            ),
            width: frame.width,
            height: frame.height
        )
    }

    private static func clampedOrigin(
        _ value: CGFloat,
        minimum: CGFloat,
        maximum: CGFloat
    ) -> CGFloat {
        guard maximum >= minimum else { return minimum }
        return min(maximum, max(minimum, value))
    }

    private static func intersectionArea(_ lhs: NSRect, _ rhs: NSRect) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        guard !intersection.isNull else { return 0 }
        return intersection.width * intersection.height
    }

    private static func squaredDistance(from point: NSPoint, to rect: NSRect) -> CGFloat {
        let x = min(rect.maxX, max(rect.minX, point.x))
        let y = min(rect.maxY, max(rect.minY, point.y))
        let dx = point.x - x
        let dy = point.y - y
        return dx * dx + dy * dy
    }
}

struct CharacterRenderEnvironment: Equatable, Sendable {
    var panelOrdered: Bool
    var occlusionVisible: Bool
    var screenAwake: Bool
    var userSessionActive: Bool
    var terminating: Bool

    var shouldRender: Bool {
        panelOrdered
            && occlusionVisible
            && screenAwake
            && userSessionActive
            && !terminating
    }
}

struct CharacterRenderVisibilityTracker: Sendable {
    private var lastValue: Bool?

    mutating func update(_ environment: CharacterRenderEnvironment) -> Bool? {
        let value = environment.shouldRender
        guard value != lastValue else { return nil }
        lastValue = value
        return value
    }
}

enum CharacterDragEnd: Equatable, Sendable {
    case click
    case dragged(NSRect)
}

struct CharacterDragGesture: Sendable {
    static let threshold: CGFloat = 4

    private var initialPoint: NSPoint?
    private var initialFrame: NSRect?
    private var didBeginDragging = false

    mutating func begin(at point: NSPoint, frame: NSRect) {
        initialPoint = point
        initialFrame = frame
        didBeginDragging = false
    }

    mutating func update(to point: NSPoint) -> NSRect? {
        guard let initialPoint, let initialFrame else { return nil }
        let dx = point.x - initialPoint.x
        let dy = point.y - initialPoint.y
        if !didBeginDragging {
            let distanceSquared = dx * dx + dy * dy
            guard distanceSquared >= Self.threshold * Self.threshold else { return nil }
            didBeginDragging = true
        }
        return initialFrame.offsetBy(dx: dx, dy: dy)
    }

    mutating func end(at point: NSPoint) -> CharacterDragEnd {
        let finalFrame = update(to: point)
        let result: CharacterDragEnd
        if didBeginDragging, let finalFrame {
            result = .dragged(finalFrame)
        } else {
            result = .click
        }
        initialPoint = nil
        initialFrame = nil
        didBeginDragging = false
        return result
    }
}
