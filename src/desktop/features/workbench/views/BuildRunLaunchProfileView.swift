import MinkDesignSystem
import SwiftUI

/// Launch profile picker (`dl66r`) and malformed profile error dialog
/// (`tepyV`) for #98.
@MainActor
public struct BuildRunLaunchProfileView: View {
    static let primaryFill = Color(red: 0x29 / 255.0, green: 0x6C / 255.0, blue: 0xC6 / 255.0)

    @Bindable private var buildRun: BuildRunController
    public let maxHeight: CGFloat

    public init(buildRun: BuildRunController, maxHeight: CGFloat = 520) {
        self.buildRun = buildRun
        self.maxHeight = maxHeight
    }

    private var projectName: String {
        if let target = buildRun.selectedTarget {
            return target.name
        }
        let component = URL(fileURLWithPath: buildRun.workspacePath).lastPathComponent
        return component.isEmpty ? "Target" : component
    }

    private var frameworkLabel: String {
        guard let framework = buildRun.selection?.framework,
              !framework.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "default"
        }
        return framework
    }

    private var configurationTitle: String {
        (buildRun.selection?.configuration ?? .debug).title
    }

    private var contextText: String {
        "\(projectName) · \(frameworkLabel) · \(configurationTitle)"
    }

    private var validationError: BuildRunLaunchProfileError? {
        buildRun.selectedProfile?.validationError ?? buildRun.malformedProfileError
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            if let error = validationError {
                malformedDialog(error)
            } else {
                pickerDialog
            }
        }
        .onExitCommand {
            buildRun.dismissLaunchProfilePopover()
        }
    }

    // MARK: - Picker (`dl66r`)

    private var estimatedMiddleHeight: CGFloat {
        let profiles = buildRun.launchProfilesReport?.profiles ?? []
        var height: CGFloat = 24 + CGFloat(profiles.count) * 44
        if let profile = buildRun.selectedProfile, profile.validationError == nil {
            let extraArgLines = max(0, (profile.argsDisplay.count - 1) / 48)
            height += 146 + CGFloat(extraArgLines) * 16 + 26 + CGFloat(max(1, profile.environment.count)) * 22 + 12
        } else if profiles.isEmpty {
            height += 38
        }
        return height
    }

    private var pickerDialog: some View {
        let middleMaxHeight = max(140, maxHeight - 112)
        let needsScroll = estimatedMiddleHeight > middleMaxHeight
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    MinkCrispText(
                        "Launch profile",
                        size: 14,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        lineLimit: 1
                    )
                    MinkCrispText(
                        contextText,
                        size: 11,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                }
                Spacer(minLength: 8)
                Button {
                    buildRun.dismissLaunchProfilePopover()
                } label: {
                    MinkIcon(
                        .x,
                        size: 14,
                        accessibilityLabel: nil,
                        appliesBakedRotation: false,
                        tint: MinkPalette.sub.color
                    )
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close launch profile")
                .accessibilityIdentifier("buildRun.launchProfile.close")
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 8)

            divider

            if needsScroll {
                ScrollView(.vertical) {
                    pickerMiddleContent
                }
                .frame(height: middleMaxHeight)
            } else {
                pickerMiddleContent
            }

            divider
                .padding(.top, 6)

            pickerFooter
        }
        .frame(width: 420)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(MinkPalette.rail.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.16), radius: 14, x: 0, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("buildRun.launchProfile")
    }

    private var pickerMiddleContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            MinkCrispText(
                "PROFILES",
                size: 10,
                weight: .regular,
                family: .monospaced,
                color: MinkPalette.sub.color,
                lineLimit: 1
            )
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 4)

            VStack(spacing: 4) {
                ForEach(buildRun.launchProfilesReport?.profiles ?? []) { profile in
                    profileRow(profile)
                }
            }
            .padding(.horizontal, 8)

            if let profile = buildRun.selectedProfile, profile.validationError == nil {
                effectiveSection(profile)
            } else if let report = buildRun.launchProfilesReport, report.profiles.isEmpty {
                MinkCrispText(
                    "No launch profiles found in launchSettings.json.",
                    size: 11,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(MinkPalette.line.color)
            .frame(height: 1)
            .accessibilityHidden(true)
    }

    private func profileRow(_ profile: BuildRunLaunchProfile) -> some View {
        let selected = buildRun.selectedProfileName == profile.name
        let hasError = profile.validationError != nil
        var labelParts = [profile.name, profile.detail]
        if profile.isDefault { labelParts.append("Default") }
        if hasError { labelParts.append("Invalid") }
        let accessibilityText = labelParts.joined(separator: ", ")

        return Button {
            buildRun.selectLaunchProfile(profile.name)
        } label: {
            HStack(spacing: 8) {
                MinkIcon(
                    selected ? .circleCheck : .circleDot,
                    size: 14,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: selected ? MinkPalette.link.color : MinkPalette.sub.color
                )
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    MinkCrispText(
                        profile.name,
                        size: 12,
                        weight: selected ? .semibold : .regular,
                        color: MinkPalette.ink.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                    MinkCrispText(
                        profile.detail,
                        size: 10,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                }
                Spacer(minLength: 8)
                if hasError {
                    MinkIcon(
                        .triangleAlert,
                        size: 12,
                        accessibilityLabel: nil,
                        appliesBakedRotation: false,
                        tint: MinkPalette.warn.color
                    )
                    .accessibilityHidden(true)
                }
                if profile.isDefault {
                    MinkCrispText(
                        "Default",
                        size: 10,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 40)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(selected ? MinkPalette.selection.color : Color.clear)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(
                                selected ? MinkPalette.link.color : Color.clear,
                                lineWidth: 1
                            )
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("buildRun.launchProfile.row.\(profile.name)")
    }

    @ViewBuilder
    private func effectiveSection(_ profile: BuildRunLaunchProfile) -> some View {
        divider
            .padding(.horizontal, 14)
            .padding(.top, 8)

        MinkCrispText(
            "EFFECTIVE · \(profile.name.uppercased())",
            size: 10,
            weight: .regular,
            family: .monospaced,
            color: MinkPalette.sub.color,
            lineLimit: 1
        )
        .padding(.horizontal, 14)
        .padding(.top, 9)

        HStack(alignment: .firstTextBaseline, spacing: 8) {
            MinkCrispText(
                "Working directory",
                size: 11,
                weight: .regular,
                color: MinkPalette.sub.color,
                lineLimit: 1
            )
            .frame(width: 112, alignment: .leading)
            MinkCrispText(
                profile.workingDirectoryDisplay,
                size: 11,
                weight: .regular,
                family: .monospaced,
                color: MinkPalette.ink.color,
                lineLimit: 1
            )
            .accessibilityIdentifier("buildRun.launchProfile.workingDir")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                MinkCrispText(
                    "Arguments",
                    size: 11,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    lineLimit: 1
                )
                Spacer(minLength: 8)
                MinkCrispText(
                    "quotes & empty args kept",
                    size: 10,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    lineLimit: 1
                )
            }

            let argumentText = profile.args.isEmpty ? "No arguments" : profile.argsDisplay
            MinkCrispText(
                argumentText,
                size: 11,
                weight: .regular,
                family: .monospaced,
                color: profile.args.isEmpty ? MinkPalette.sub.color : MinkPalette.ink.color,
                horizontalAlignment: .leading,
                lineLimit: nil
            )
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(MinkPalette.bar.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(MinkPalette.line.color, lineWidth: 1)
            )
            .accessibilityIdentifier("buildRun.launchProfile.args")
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)

        divider
            .padding(.horizontal, 14)
            .padding(.top, 8)

        let envHeader = profile.maskedEnvCount > 0
            ? "ENVIRONMENT · \(profile.maskedEnvCount) MASKED"
            : "ENVIRONMENT"
        MinkCrispText(
            envHeader,
            size: 10,
            weight: .regular,
            family: .monospaced,
            color: MinkPalette.sub.color,
            lineLimit: 1
        )
        .padding(.horizontal, 14)
        .padding(.top, 9)
        .padding(.bottom, 4)

        VStack(alignment: .leading, spacing: 4) {
            if profile.environment.isEmpty {
                MinkCrispText(
                    "No environment variables",
                    size: 11,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    lineLimit: 1
                )
            } else {
                ForEach(profile.environment) { entry in
                    environmentRow(entry)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    private func environmentRow(_ entry: BuildRunEnvEntry) -> some View {
        let rowLabel: String
        if entry.isMasked {
            rowLabel = "\(entry.key), ••••••••••••, Masked"
        } else {
            rowLabel = "\(entry.key), \(entry.displayValue)"
        }
        return HStack(spacing: 8) {
            MinkCrispText(
                entry.key,
                size: 10,
                weight: .regular,
                family: .monospaced,
                color: MinkPalette.ink.color,
                lineLimit: 1
            )
            .frame(width: 176, alignment: .leading)
            if entry.isMasked {
                HStack(spacing: 6) {
                    MinkCrispText(
                        "••••••••••••",
                        size: 10,
                        weight: .regular,
                        family: .monospaced,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                    MinkIcon(
                        .lockKeyhole,
                        size: 10,
                        accessibilityLabel: nil,
                        appliesBakedRotation: false,
                        tint: MinkPalette.sub.color
                    )
                    .accessibilityHidden(true)
                    MinkCrispText(
                        "Masked",
                        size: 10,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                }
            } else {
                MinkCrispText(
                    entry.displayValue,
                    size: 10,
                    weight: .regular,
                    family: .monospaced,
                    color: MinkPalette.pass.color,
                    lineLimit: 1
                )
            }
            Spacer(minLength: 0)
        }
        .frame(height: 18)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rowLabel)
        .accessibilityIdentifier("buildRun.launchProfile.env.\(entry.key)")
    }

    private var pickerFooter: some View {
        HStack(spacing: 10) {
            Button {
                buildRun.openLaunchSettings()
            } label: {
                HStack(spacing: 5) {
                    MinkIcon(
                        .fileCode,
                        size: 12,
                        accessibilityLabel: nil,
                        appliesBakedRotation: false,
                        tint: MinkPalette.link.color
                    )
                    .accessibilityHidden(true)
                    MinkCrispText(
                        "Open launchSettings.json",
                        size: 11,
                        weight: .regular,
                        color: MinkPalette.link.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open launchSettings.json")
            .accessibilityIdentifier("buildRun.launchProfile.openSettings")

            Spacer(minLength: 8)

            Button {
                buildRun.dismissLaunchProfilePopover()
            } label: {
                MinkCrispText(
                    "Cancel",
                    size: 11,
                    weight: .medium,
                    color: MinkPalette.ink.color,
                    lineLimit: 1,
                    accessibilityHidden: true
                )
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(MinkPalette.bar.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel")
            .accessibilityIdentifier("buildRun.launchProfile.cancel")

            Button {
                buildRun.requestRun()
                buildRun.dismissLaunchProfilePopover()
            } label: {
                HStack(spacing: 5) {
                    MinkIcon(
                        .play,
                        size: 11,
                        accessibilityLabel: nil,
                        appliesBakedRotation: false,
                        tint: MinkPalette.onPrimary.color
                    )
                    .accessibilityHidden(true)
                    MinkCrispText(
                        "Run",
                        size: 11,
                        weight: .semibold,
                        color: MinkPalette.onPrimary.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                }
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Self.primaryFill)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!buildRun.canRunSelectedTarget)
            .accessibilityLabel("Run")
            .accessibilityIdentifier("buildRun.launchProfile.run")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Malformed (`tepyV`)

    private func malformedDialog(_ error: BuildRunLaunchProfileError) -> some View {
        let profileName = error.profileName ?? buildRun.selectedProfileName ?? "Launch profile"
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                MinkIcon(
                    .circleX,
                    size: 18,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.fail.color
                )
                .padding(.top, 1)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    MinkCrispText(
                        "Launch profile is invalid",
                        size: 15,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        lineLimit: 1
                    )
                    MinkCrispText(
                        contextText,
                        size: 12,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                }
                Spacer(minLength: 8)
                Button {
                    buildRun.dismissLaunchProfilePopover()
                } label: {
                    MinkIcon(
                        .x,
                        size: 15,
                        accessibilityLabel: nil,
                        appliesBakedRotation: false,
                        tint: MinkPalette.sub.color
                    )
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close launch profile")
                .accessibilityIdentifier("buildRun.launchProfile.close")
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 12)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("buildRun.launchProfile")

            divider

            VStack(alignment: .leading, spacing: 6) {
                MinkCrispText(
                    "PROFILE",
                    size: 10,
                    weight: .regular,
                    family: .monospaced,
                    color: MinkPalette.sub.color,
                    lineLimit: 1
                )
                .padding(.top, 8)

                HStack(spacing: 8) {
                    MinkCrispText(
                        profileName,
                        size: 13,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        lineLimit: 1
                    )
                    Spacer(minLength: 8)
                    MinkCrispText(
                        "Not started",
                        size: 12,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                }

                MinkCrispText(
                    "INVALID FIELD",
                    size: 10,
                    weight: .regular,
                    family: .monospaced,
                    color: MinkPalette.sub.color,
                    lineLimit: 1
                )
                .padding(.top, 10)

                invalidFieldBox(error)

                MinkCrispText(
                    error.message,
                    size: 13,
                    weight: .regular,
                    color: MinkPalette.ink.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
                .padding(.top, 8)

                MinkCrispText(
                    "No process was started. Run stays disabled until the profile is valid.",
                    size: 12,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 16)

            divider

            HStack(spacing: 14) {
                Spacer(minLength: 0)
                Button {
                    buildRun.dismissLaunchProfilePopover()
                } label: {
                    MinkCrispText(
                        "Cancel",
                        size: 12,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                    .frame(height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancel")
                .accessibilityIdentifier("buildRun.launchProfile.cancel")

                Button {
                    buildRun.openLaunchSettings()
                } label: {
                    MinkCrispText(
                        "Open launchSettings.json",
                        size: 12,
                        weight: .medium,
                        color: MinkPalette.onPrimary.color,
                        horizontalAlignment: .center,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                    .padding(.horizontal, 12)
                    .frame(width: 196, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Self.primaryFill)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open launchSettings.json")
                .accessibilityIdentifier("buildRun.launchProfile.openSettings")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
        }
        .frame(width: 500)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(MinkPalette.rail.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.22), radius: 18, x: 0, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("buildRun.launchProfile.malformed")
    }

    private func invalidFieldBox(_ error: BuildRunLaunchProfileError) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            MinkCrispText(
                error.fieldPath,
                size: 12,
                weight: .regular,
                family: .monospaced,
                color: MinkPalette.link.color,
                lineLimit: 1
            )
            .accessibilityIdentifier("buildRun.launchProfile.malformed.field")

            MinkCrispText(
                error.invalidValue,
                size: 12,
                weight: .regular,
                family: .monospaced,
                color: MinkPalette.fail.color,
                lineLimit: 1
            )
            .padding(.horizontal, 4)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color(red: 0xF4 / 255.0, green: 0x47 / 255.0, blue: 0x47 / 255.0).opacity(0.125))
            )
            .accessibilityIdentifier("buildRun.launchProfile.malformed.value")

            MinkCrispText(
                error.expected,
                size: 11,
                weight: .regular,
                color: MinkPalette.sub.color,
                horizontalAlignment: .leading,
                lineLimit: nil
            )
            .accessibilityIdentifier("buildRun.launchProfile.malformed.expected")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(MinkPalette.console.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
    }
}
