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
        let hasSelected = profiles.contains { buildRun.selectedProfileName == $0.name }
        let selectedHeight: CGFloat = hasSelected ? 42 : 0
        let unselectedCount = hasSelected ? max(0, profiles.count - 1) : profiles.count
        var height: CGFloat = 34 + selectedHeight + CGFloat(unselectedCount) * 26
        if let profile = buildRun.selectedProfile, profile.validationError == nil {
            let extraArgLines = max(0, (profile.argsDisplay.count - 1) / 48)
            height += 118 + CGFloat(extraArgLines) * 16 + 30 + CGFloat(max(1, profile.environment.count)) * 20 + 14
        } else if profiles.isEmpty {
            height += 38
        }
        return height
    }

    private var pickerDialog: some View {
        let middleMaxHeight = max(140, maxHeight - 110)
        let needsScroll = estimatedMiddleHeight > middleMaxHeight
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MinkPalette.selection.color)
                    .frame(width: 26, height: 26)
                    .overlay(
                        MinkIcon(
                            .rocket,
                            size: 14,
                            accessibilityLabel: nil,
                            appliesBakedRotation: false,
                            tint: MinkPalette.link.color
                        )
                    )
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    MinkCrispText(
                        "Launch profile",
                        size: 15,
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
            .padding(.horizontal, 16)
            .frame(height: 52)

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

            pickerFooter
        }
        .frame(width: 440)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(MinkPalette.rail.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.18), radius: 16, x: 0, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("buildRun.launchProfile")
    }

    private var pickerMiddleContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            MinkCrispText(
                "LAUNCH PROFILES",
                size: 10,
                weight: .regular,
                family: .monospaced,
                color: MinkPalette.sub.color,
                lineLimit: 1
            )
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 6)

            VStack(spacing: 2) {
                ForEach(buildRun.launchProfilesReport?.profiles ?? []) { profile in
                    profileRow(profile)
                }
            }
            .padding(.horizontal, 10)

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
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .padding(.bottom, 10)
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
            Group {
                if selected {
                    HStack(spacing: 8) {
                        MinkIcon(
                            .circleCheck,
                            size: 16,
                            accessibilityLabel: nil,
                            appliesBakedRotation: false,
                            tint: MinkPalette.link.color
                        )
                        .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 2) {
                            MinkCrispText(
                                profile.name,
                                size: 13,
                                weight: .semibold,
                                color: MinkPalette.ink.color,
                                lineLimit: 1,
                                accessibilityHidden: true
                            )
                            MinkCrispText(
                                profile.detail,
                                size: 11,
                                weight: .regular,
                                color: MinkPalette.sub.color,
                                lineLimit: 1,
                                truncationMode: .tail,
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
                            defaultBadge
                        }
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 18)
                    .frame(height: 42)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(MinkPalette.selection.color)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(MinkPalette.link.color, lineWidth: 1)
                            )
                    )
                } else {
                    HStack(spacing: 9) {
                        MinkIcon(
                            .circle,
                            size: 11,
                            accessibilityLabel: nil,
                            appliesBakedRotation: false,
                            tint: MinkPalette.sub.color
                        )
                        .accessibilityHidden(true)

                        MinkCrispText(
                            profile.name,
                            size: 12,
                            weight: .regular,
                            color: MinkPalette.ink.color,
                            lineLimit: 1,
                            accessibilityHidden: true
                        )
                        .frame(width: 124, alignment: .leading)

                        MinkCrispText(
                            profile.detail,
                            size: 11,
                            weight: .regular,
                            color: MinkPalette.sub.color,
                            lineLimit: 1,
                            truncationMode: .tail,
                            accessibilityHidden: true
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)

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
                            defaultBadge
                        }
                    }
                    .padding(.leading, 14)
                    .padding(.trailing, 14)
                    .frame(height: 26)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("buildRun.launchProfile.row.\(profile.name)")
    }

    private var defaultBadge: some View {
        MinkCrispText(
            "Default",
            size: 10,
            weight: .regular,
            color: MinkPalette.sub.color,
            lineLimit: 1,
            accessibilityHidden: true
        )
        .frame(width: 52, height: 20)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(MinkPalette.rail.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func effectiveSection(_ profile: BuildRunLaunchProfile) -> some View {
        divider
            .padding(.horizontal, 16)
            .padding(.top, 10)

        MinkCrispText(
            "EFFECTIVE CONFIGURATION",
            size: 10,
            weight: .regular,
            family: .monospaced,
            color: MinkPalette.sub.color,
            lineLimit: 1
        )
        .padding(.horizontal, 16)
        .padding(.top, 10)

        HStack(alignment: .firstTextBaseline, spacing: 8) {
            MinkCrispText(
                "Working directory",
                size: 11,
                weight: .regular,
                color: MinkPalette.sub.color,
                lineLimit: 1
            )
            .frame(width: 134, alignment: .leading)
            MinkCrispText(
                profile.workingDirectoryDisplay,
                size: 12,
                weight: .regular,
                family: .monospaced,
                color: MinkPalette.ink.color,
                lineLimit: 1
            )
            .accessibilityIdentifier("buildRun.launchProfile.workingDir")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)

        VStack(alignment: .leading, spacing: 5) {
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
                size: 12,
                weight: .regular,
                family: .monospaced,
                color: profile.args.isEmpty ? MinkPalette.sub.color : MinkPalette.ink.color,
                horizontalAlignment: .leading,
                lineLimit: nil
            )
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MinkPalette.bar.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(MinkPalette.line.color, lineWidth: 1)
            )
            .accessibilityIdentifier("buildRun.launchProfile.args")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)

        divider
            .padding(.horizontal, 16)
            .padding(.top, 14)

        HStack(spacing: 6) {
            MinkCrispText(
                "ENVIRONMENT VARIABLES",
                size: 10,
                weight: .regular,
                family: .monospaced,
                color: MinkPalette.sub.color,
                lineLimit: 1
            )
            Spacer(minLength: 8)
            if profile.maskedEnvCount > 0 {
                HStack(spacing: 4) {
                    MinkIcon(
                        .lockKeyhole,
                        size: 10,
                        accessibilityLabel: nil,
                        appliesBakedRotation: false,
                        tint: MinkPalette.sub.color
                    )
                    .accessibilityHidden(true)
                    MinkCrispText(
                        "\(profile.maskedEnvCount) masked",
                        size: 10,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 6)

        VStack(alignment: .leading, spacing: 2) {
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
        .padding(.horizontal, 16)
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
                size: 11,
                weight: .regular,
                family: .monospaced,
                color: MinkPalette.ink.color,
                lineLimit: 1
            )
            .frame(width: 188, alignment: .leading)
            if entry.isMasked {
                MinkCrispText(
                    "••••••••••••",
                    size: 11,
                    weight: .regular,
                    family: .monospaced,
                    color: MinkPalette.sub.color,
                    lineLimit: 1
                )
                Spacer(minLength: 4)
                HStack(spacing: 5) {
                    MinkIcon(
                        .lockKeyhole,
                        size: 11,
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
                    size: 11,
                    weight: .regular,
                    family: .monospaced,
                    color: MinkPalette.pass.color,
                    lineLimit: 1
                )
                Spacer(minLength: 0)
            }
        }
        .frame(height: 20)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rowLabel)
        .accessibilityIdentifier("buildRun.launchProfile.env.\(entry.key)")
    }

    private var pickerFooter: some View {
        HStack(spacing: 12) {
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
                        size: 12,
                        weight: .medium,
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
                    size: 12,
                    weight: .medium,
                    color: MinkPalette.ink.color,
                    lineLimit: 1,
                    accessibilityHidden: true
                )
                .frame(width: 72, height: 28)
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
                HStack(spacing: 6) {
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
                        size: 12,
                        weight: .semibold,
                        color: MinkPalette.onPrimary.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                }
                .frame(width: 84, height: 28)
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
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Malformed (`tepyV`)

    private func malformedDialog(_ error: BuildRunLaunchProfileError) -> some View {
        let profileName = error.profileName ?? buildRun.selectedProfileName ?? "Launch profile"
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                MinkIcon(
                    .circleX,
                    size: 18,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.fail.color
                )
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    MinkCrispText(
                        "Launch profile is invalid",
                        size: 15,
                        weight: .semibold,
                        color: MinkPalette.popoverTextPrimary.color,
                        lineLimit: 1
                    )
                    MinkCrispText(
                        contextText,
                        size: 11,
                        weight: .regular,
                        color: MinkPalette.popoverTextSecondary.color,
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
                        tint: MinkPalette.popoverTextSecondary.color
                    )
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close launch profile")
                .accessibilityIdentifier("buildRun.launchProfile.close")
            }
            .padding(.horizontal, 16)
            .frame(height: 54)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("buildRun.launchProfile")

            popoverDivider

            HStack(spacing: 8) {
                MinkCrispText(
                    profileName,
                    size: 13,
                    weight: .medium,
                    color: MinkPalette.popoverTextPrimary.color,
                    lineLimit: 1
                )
                Spacer(minLength: 8)
                MinkCrispText(
                    "Not started",
                    size: 11,
                    weight: .regular,
                    color: MinkPalette.popoverTextSecondary.color,
                    lineLimit: 1
                )
                .frame(width: 90, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(MinkPalette.popoverControlSurface.color)
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            popoverDivider
                .padding(.horizontal, 16)

            VStack(alignment: .leading, spacing: 8) {
                MinkCrispText(
                    "INVALID FIELD",
                    size: 10,
                    weight: .semibold,
                    color: MinkPalette.popoverTextSecondary.color,
                    lineLimit: 1
                )

                invalidFieldBox(error)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            popoverDivider
                .padding(.horizontal, 16)

            HStack(alignment: .top, spacing: 6) {
                MinkIcon(
                    .circleX,
                    size: 14,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.fail.color
                )
                .padding(.top, 2)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    MinkCrispText(
                        error.message,
                        size: 12,
                        weight: .medium,
                        color: MinkPalette.popoverTextPrimary.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                    MinkCrispText(
                        "No process was started. Run stays disabled until the profile is valid.",
                        size: 11,
                        weight: .regular,
                        color: MinkPalette.popoverTextSecondary.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            popoverDivider

            HStack(spacing: 12) {
                Spacer(minLength: 0)
                Button {
                    buildRun.dismissLaunchProfilePopover()
                } label: {
                    MinkCrispText(
                        "Cancel",
                        size: 12,
                        weight: .medium,
                        color: MinkPalette.popoverTextPrimary.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                    .frame(width: 68, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(MinkPalette.popoverControlSurface.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(MinkPalette.popoverBorder.color, lineWidth: 1)
                    )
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
                        weight: .semibold,
                        color: MinkPalette.onPrimary.color,
                        horizontalAlignment: .center,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                    .frame(width: 168, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(MinkPalette.checkpointAccent.color)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open launchSettings.json")
                .accessibilityIdentifier("buildRun.launchProfile.openSettings")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 440)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(MinkPalette.popoverSurface.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(MinkPalette.popoverBorder.color, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.22), radius: 18, x: 0, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("buildRun.launchProfile.malformed")
    }

    private var popoverDivider: some View {
        Rectangle()
            .fill(MinkPalette.popoverSeparator.color)
            .frame(height: 1)
            .accessibilityHidden(true)
    }

    private func invalidFieldBox(_ error: BuildRunLaunchProfileError) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            MinkCrispText(
                error.fieldPath,
                size: 11,
                weight: .regular,
                family: .monospaced,
                color: MinkPalette.link.color,
                lineLimit: 1
            )
            .accessibilityIdentifier("buildRun.launchProfile.malformed.field")

            MinkCrispText(
                error.invalidValue,
                size: 11,
                weight: .regular,
                family: .monospaced,
                color: MinkPalette.fail.color,
                lineLimit: 1
            )
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color(hex: "#F8514920"))
            )
            .accessibilityIdentifier("buildRun.launchProfile.malformed.value")

            MinkCrispText(
                error.expected,
                size: 11,
                weight: .regular,
                color: MinkPalette.popoverTextSecondary.color,
                horizontalAlignment: .leading,
                lineLimit: nil
            )
            .accessibilityIdentifier("buildRun.launchProfile.malformed.expected")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(MinkPalette.popoverEditorSurface.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(MinkPalette.popoverSeparator.color, lineWidth: 1)
        )
    }
}
