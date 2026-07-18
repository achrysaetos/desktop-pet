# Tight Character Framing and Conversation Overlap Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Remove the avatar camera's extra fit margin and place the conversation surface 18% of the character height inside the character panel while preserving screen clamping and below fallback.

**Architecture:** Keep the existing native panel, WebView, renderer, and placement boundaries. Tighten only the TypeScript camera-fit default, then make Swift conversation placement clamp horizontal position independently before choosing the vertically viable side. Regenerate the checked-in embedded renderer after the source change.

**Tech Stack:** Swift 6, AppKit, XCTest, TypeScript 6, Three.js, Vitest, Vite

## Global Constraints

- Camera fit margin is exactly `1.0`; no extra animation safety margin is retained.
- Conversation overlap is exactly 18% of the current character panel height.
- Small, medium, and large panel sizes remain 160 × 256, 220 × 352, and 280 × 448.
- Existing screen inset, screen clamping, below fallback, renderer fallback, hit testing, and persistence remain in place.
- No renderer-to-native geometry protocol or new dependency is introduced.

---

### Task 1: Tighten avatar camera framing

**Files:**
- Modify: `Character/src/cameraFrame.test.ts:7-18`
- Modify: `Character/src/cameraFrame.ts:9-14`
- Modify generated output: `Character/Embedded/assets/character.js`

**Interfaces:**
- Consumes: `computeCameraFrame(bounds: Box3, verticalFovDegrees: number, aspect: number, margin?: number): CameraFrame`
- Produces: the same function signature with a default margin of `1.0`

- [ ] **Step 1: Write the failing default-margin test**

Replace the first test in `Character/src/cameraFrame.test.ts` with:

```ts
it("uses exact avatar bounds by default while retaining depth clearance", () => {
  const bounds = new Box3(
    new Vector3(-0.5, 0, -0.5),
    new Vector3(0.5, 2, 0.5),
  );

  const frame = computeCameraFrame(bounds, 30, 1);
  const expectedFit = 1 / Math.tan(MathUtils.degToRad(15));

  expect(frame.target.toArray()).toEqual([0, 1, 0]);
  expect(frame.distance).toBeCloseTo(expectedFit + 0.5, 10);
});
```

- [ ] **Step 2: Run the test and verify RED**

Run from `Character/`:

```bash
npm test -- src/cameraFrame.test.ts
```

Expected: FAIL because the actual distance still contains `expectedFit * 1.15`.

- [ ] **Step 3: Remove the extra default camera margin**

Change the default parameter in `Character/src/cameraFrame.ts`:

```ts
export function computeCameraFrame(
  bounds: Box3,
  verticalFovDegrees: number,
  aspect: number,
  margin = 1,
): CameraFrame {
```

Do not change validation, depth clearance, or explicit-margin behavior.

- [ ] **Step 4: Run the focused test and verify GREEN**

Run from `Character/`:

```bash
npm test -- src/cameraFrame.test.ts
```

Expected: all camera-frame tests pass.

- [ ] **Step 5: Regenerate and verify the checked-in embedded renderer**

Run from `Character/`:

```bash
npm run sync:embedded
npm run check:embedded
```

Expected: the embedded bundle is regenerated from the modified TypeScript and the freshness check passes.

- [ ] **Step 6: Commit the camera-framing change**

```bash
git add Character/src/cameraFrame.ts Character/src/cameraFrame.test.ts Character/Embedded/assets/character.js
git commit -m "fix: tighten character camera framing"
```

---

### Task 2: Overlap the conversation surface with the character

**Files:**
- Modify: `DesktopPetTests/ConversationPlacementTests.swift`
- Modify: `DesktopPet/Character/CharacterPlacement.swift:24-30,162-211`

**Interfaces:**
- Consumes: `CharacterPlacement.conversationPlacement(surfaceSize:characterFrame:visibleFrame:)`
- Produces: the same function signature, using `conversationOverlapRatio == 0.18` for above placement

- [ ] **Step 1: Write the failing default/reset placement test**

Add to `ConversationPlacementTests`:

```swift
func testResetPositionPlacesConversationAboveWithEighteenPercentOverlap() {
    let visible = NSRect(x: 0, y: 0, width: 1_600, height: 1_000)
    let characterSize = CharacterScale.medium.windowSize
    let characterFrame = NSRect(
        origin: CharacterPlacement.resetOrigin(size: characterSize, in: visible),
        size: characterSize
    )

    let placement = CharacterPlacement.conversationPlacement(
        surfaceSize: NSSize(width: 300, height: 80),
        characterFrame: characterFrame,
        visibleFrame: visible
    )

    XCTAssertEqual(placement.side, .above)
    XCTAssertEqual(placement.frame.origin.x, 1_288, accuracy: 0.001)
    XCTAssertEqual(placement.frame.origin.y, 888.64, accuracy: 0.001)
    XCTAssertEqual(placement.frame.size, NSSize(width: 300, height: 80))
}
```

Update the existing above expectation to assert the overlapping vertical origin:

```swift
XCTAssertEqual(above.side, .above)
XCTAssertEqual(above.frame.origin.x, 460, accuracy: 0.001)
XCTAssertEqual(above.frame.origin.y, 588.64, accuracy: 0.001)
XCTAssertEqual(above.frame.size, surface)
```

Update the unusually-small-screen expectation because the overlap gives the above side more usable room:

```swift
XCTAssertEqual(placement.side, .above)
XCTAssertEqual(placement.frame, NSRect(x: 12, y: 12, width: 226, height: 156))
```

Keep the existing below-fallback assertions unchanged.

- [ ] **Step 2: Run the placement tests and verify RED**

Run from the repository root:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -only-testing:DesktopPetTests/ConversationPlacementTests
```

Expected: FAIL because reset/default placement still selects `below`, and the above frame still uses the positive 10-point gap.

- [ ] **Step 3: Implement proportional overlap with independent horizontal clamping**

Add the placement constant while retaining `conversationGap` for below placement:

```swift
static let conversationGap: CGFloat = 10
static let conversationOverlapRatio: CGFloat = 0.18
static let conversationVisibleInset: CGFloat = 12
```

In `conversationPlacement`, calculate a horizontally clamped origin before testing vertical candidates, then use overlap for the above candidate:

```swift
let centeredX = characterFrame.midX - size.width / 2
let minimumX = usableFrame.minX
let maximumX = max(minimumX, usableFrame.maxX - size.width)
let clampedX = min(max(centeredX, minimumX), maximumX)
let overlap = characterFrame.height * conversationOverlapRatio
let aboveOrigin = NSPoint(
    x: clampedX,
    y: characterFrame.maxY - overlap
)
let belowOrigin = NSPoint(
    x: clampedX,
    y: characterFrame.minY - conversationGap - size.height
)
```

Keep the existing `contains` checks. When neither candidate fits, compare the actual vertical capacity of the overlapping position:

```swift
let roomAbove = usableFrame.maxY - characterFrame.maxY + overlap
let roomBelow = characterFrame.minY - usableFrame.minY - conversationGap
side = roomAbove >= roomBelow ? .above : .below
proposedOrigin = side == .above ? aboveOrigin : belowOrigin
```

Retain final `clampedOrigin` construction so tiny-screen behavior stays bounded.

- [ ] **Step 4: Run the placement tests and verify GREEN**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -only-testing:DesktopPetTests/ConversationPlacementTests
```

Expected: all conversation-placement tests pass.

- [ ] **Step 5: Commit the conversation-placement change**

```bash
git add DesktopPet/Character/CharacterPlacement.swift DesktopPetTests/ConversationPlacementTests.swift
git commit -m "fix: overlap conversation with character"
```

---

### Task 3: Run complete verification

**Files:**
- Verify only; no production files are introduced.

**Interfaces:**
- Consumes: the camera-framing and conversation-placement changes from Tasks 1 and 2
- Produces: verified renderer assets and a passing macOS application test suite

- [ ] **Step 1: Run the complete renderer gate**

Run from `Character/`:

```bash
npm run check
```

Expected: Vitest, typecheck, development build, production build, production verification, and embedded freshness verification all pass.

- [ ] **Step 2: Run the complete macOS test suite**

Run from the repository root:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
```

Expected: `** TEST SUCCEEDED **` with zero failures.

- [ ] **Step 3: Verify repository integrity and scope**

Run:

```bash
git diff --check HEAD~2..HEAD
git status --short --branch
```

Expected: no whitespace errors and no uncommitted implementation changes.
