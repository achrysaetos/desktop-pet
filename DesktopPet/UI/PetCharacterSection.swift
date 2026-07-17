import SwiftUI

struct PetCharacterSection: View {
    @ObservedObject var characterSettings: CharacterSettingsModel

    var body: some View {
        PetPanelSectionContainer(title: "Character", systemImage: "person.crop.circle") {
            VStack(alignment: .leading, spacing: 9) {
                Picker("Avatar", selection: avatarSelection) {
                    Text("Female").tag(CharacterAvatar.female)
                    Text("Male").tag(CharacterAvatar.male)
                }
                .pickerStyle(.segmented)

                Picker("Size", selection: scaleSelection) {
                    Text("Small").tag(CharacterScale.small)
                    Text("Medium").tag(CharacterScale.medium)
                    Text("Large").tag(CharacterScale.large)
                }
                .pickerStyle(.segmented)

                characterSwitch("Click Through", isOn: clickThroughSelection)
                characterSwitch("Pause Animations", isOn: pausedAnimationsSelection)
                characterSwitch("Reduce Motion", isOn: reducedMotionSelection)
                characterSwitch(
                    "Dancing",
                    isOn: dancingSelection,
                    isDisabled: characterSettings.state.effectiveReducedMotion
                )

                if characterSettings.state.isDancingSuppressed {
                    Text("Dancing resumes when Reduce Motion is off.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Button("Reset Position") {
                    characterSettings.resetPosition()
                }
            }
            .controlSize(.small)
        }
    }

    private func characterSwitch(
        _ title: String,
        isOn: Binding<Bool>,
        isDisabled: Bool = false
    ) -> some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(isDisabled)
                .accessibilityLabel(title)
        }
    }

    private var avatarSelection: Binding<CharacterAvatar> {
        Binding(
            get: { characterSettings.state.avatar },
            set: { characterSettings.selectAvatar($0) }
        )
    }

    private var scaleSelection: Binding<CharacterScale> {
        Binding(
            get: { characterSettings.state.scale },
            set: { characterSettings.selectScale($0) }
        )
    }

    private var clickThroughSelection: Binding<Bool> {
        Binding(
            get: { characterSettings.state.clickThrough },
            set: { characterSettings.setClickThrough($0) }
        )
    }

    private var pausedAnimationsSelection: Binding<Bool> {
        Binding(
            get: { characterSettings.state.pausedAnimations },
            set: { characterSettings.setPausedAnimations($0) }
        )
    }

    private var reducedMotionSelection: Binding<Bool> {
        Binding(
            get: { characterSettings.state.forceReducedMotion },
            set: { characterSettings.setReducedMotion($0) }
        )
    }

    private var dancingSelection: Binding<Bool> {
        Binding(
            get: { characterSettings.state.dancing },
            set: { characterSettings.setDancing($0) }
        )
    }
}
