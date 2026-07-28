import AppKit
import XCTest
@testable import DesktopPet

@MainActor
final class DesktopPetAppTests: XCTestCase {
    func testLiveVoiceLifecyclePolicyStopsOnlyForSystemSleepAndSessionLock() {
        XCTAssertEqual(
            LiveVoiceLifecyclePolicy.endReason(
                forWorkspaceNotification: NSWorkspace.willSleepNotification
            ),
            .systemSleep
        )
        XCTAssertEqual(
            LiveVoiceLifecyclePolicy.endReason(
                forWorkspaceNotification: NSWorkspace.sessionDidResignActiveNotification
            ),
            .sessionLock
        )

        let ignored: [Notification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification,
            NSApplication.didResignActiveNotification,
            NSWorkspace.screensDidSleepNotification,
            NSApplication.didChangeScreenParametersNotification,
            NSWindow.didChangeOcclusionStateNotification,
        ]
        for name in ignored {
            XCTAssertNil(
                LiveVoiceLifecyclePolicy.endReason(forWorkspaceNotification: name),
                "\(name.rawValue) must not stop or start live voice"
            )
        }
    }

    func testTerminationSequenceShutsDownSessionBeforeDisposingUI() async {
        var actions: [String] = []

        await DesktopPetTerminationSequence.run(
            shutdownSession: {
                actions.append("session-shutdown")
            },
            disposeUI: {
                actions.append("ui-dispose")
            }
        )

        XCTAssertEqual(actions, ["session-shutdown", "ui-dispose"])
    }
}
