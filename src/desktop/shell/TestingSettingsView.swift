import MinkDesignSystem
import SwiftUI

/// Settings -> Testing panel matching Pencil `eFHlo` / `F1RdXr` (#109):
/// section tabs (`General`, `Discovery`, `Execution`, `CodeLens`, `Results`)
/// with `Discovery` active by default and the opt-in automatic test discovery
/// toggle bound to `DesktopPreferencesStore.testingAutoDiscoveryEnabled`.
@MainActor
public struct TestingSettingsView: View {
    public enum Section: String, CaseIterable, Identifiable, Sendable {
        case general
        case discovery
        case execution
        case codeLens
        case results

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .general: return "General"
            case .discovery: return "Discovery"
            case .execution: return "Execution"
            case .codeLens: return "CodeLens"
            case .results: return "Results"
            }
        }
    }

    public let preferences: DesktopPreferencesStore
    @State private var selectedSection: Section

    public init(
        preferences: DesktopPreferencesStore,
        initialSection: Section = .discovery
    ) {
        self.preferences = preferences
        self._selectedSection = State(initialValue: initialSection)
    }

    public var body: some View {
        let tabBarHeight: CGFloat = 45
        let bodyHeight = SettingsMetrics.contentHeight - tabBarHeight
        return VStack(spacing: 0) {
            sectionTabBar(height: tabBarHeight)
            ScrollView(.vertical) {
                sectionBody
                    .frame(
                        width: SettingsMetrics.contentWidth,
                        alignment: .topLeading
                    )
            }
            .frame(
                width: SettingsMetrics.contentWidth,
                height: bodyHeight,
                alignment: .topLeading
            )
            .background(SettingsTheme.windowBackground.color)
        }
        .frame(
            width: SettingsMetrics.contentWidth,
            height: SettingsMetrics.contentHeight,
            alignment: .topLeading
        )
        .background(SettingsTheme.windowBackground.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.testing.panel")
    }

    // MARK: - Section Tabs (45 pt)

    private func sectionTabBar(height: CGFloat) -> some View {
        ZStack(alignment: .bottomLeading) {
            HStack(spacing: 32) {
                ForEach(Section.allCases) { section in
                    let isSelected = selectedSection == section
                    Button {
                        selectedSection = section
                    } label: {
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            Text(section.title)
                                .font(MinkTypography.font(
                                    size: 12,
                                    weight: isSelected ? .medium : .regular,
                                    family: .ui
                                ))
                                .foregroundStyle(
                                    (isSelected ? SettingsTheme.link : SettingsTheme.sub).color
                                )
                                .lineLimit(1)
                                .fixedSize()
                            Spacer(minLength: 0)
                            RoundedRectangle(cornerRadius: 1, style: .continuous)
                                .fill(isSelected ? SettingsTheme.link.color : Color.clear)
                                .frame(height: 2)
                        }
                        .frame(height: height)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(section.title)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("settings.testing.section.\(section.rawValue)")
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 28)

            Rectangle()
                .fill(SettingsTheme.line.color)
                .frame(width: SettingsMetrics.contentWidth, height: 1)
                .accessibilityHidden(true)
        }
        .frame(width: SettingsMetrics.contentWidth, height: height, alignment: .bottomLeading)
    }

    // MARK: - Section Content

    @ViewBuilder
    private var sectionBody: some View {
        switch selectedSection {
        case .discovery:
            discoverySectionContent
        case .general:
            summarySectionContent(
                heading: "General testing",
                description: "Test Explorer stays docked in the right inspector rail and syncs live outcomes across all open editors.",
                cardTitle: "Workspace behavior",
                rows: [
                    ("Trust gate", "External test runners and adapters never start automatically in restricted workspaces"),
                    ("Target scope", "Switch between All targets or an individual test project without losing tree state"),
                    ("Cache", "Previous session outcomes reopen marked Unverified until you refresh or run tests"),
                ],
                footnote: "Use the Discovery tab to control opt-in automatic test discovery for trusted solutions."
            )
        case .execution:
            executionSectionContent
        case .codeLens:
            summarySectionContent(
                heading: "Inline test CodeLens",
                description: "Displays live test outcomes and Run or Cancel actions directly above C# test classes and methods.",
                cardTitle: "Editor integration",
                rows: [
                    ("Line numbers", "Lenses render in an overlay above declarations and never shift source line numbers"),
                    ("Live sync", "Outcomes update in lockstep with Test Explorer, including Passed, Failed, Running, Skipped and Not run"),
                    ("Keyboard access", "Focus and invoke inline Run, Run all, or Cancel actions directly from the keyboard"),
                ],
                footnote: "Inline test lenses remain available even when a language service provider is inactive."
            )
        case .results:
            summarySectionContent(
                heading: "Test results",
                description: "Inspect failure messages, expected and actual values, captured output, and clickable stack frames.",
                cardTitle: "Diagnostics and navigation",
                rows: [
                    ("Failure details", "Shows assertion messages, expected/actual values, stdout/stderr, and clickable stack frames"),
                    ("Skipped tests", "Displays the skip reason inline in the tree and in the detail panel"),
                    ("Open Declaration", "Jumps directly to source, or opens a keyboard chooser when multiple overloads match"),
                ],
                footnote: "Missing source files show an inline notice without altering your active editor or selection."
            )
        }
    }

    // MARK: - Discovery Tab (`eFHlo` / `F1RdXr`)

    private var autoDiscoveryBinding: Binding<Bool> {
        Binding(
            get: { preferences.testingAutoDiscoveryEnabled },
            set: { _ = preferences.setTestingAutoDiscoveryEnabled($0) }
        )
    }

    private var runTestsAfterBuildBinding: Binding<Bool> {
        Binding(
            get: { preferences.testingRunTestsAfterBuild },
            set: { _ = preferences.setTestingRunTestsAfterBuild($0) }
        )
    }

    private var executionSectionContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Test execution")
                    .font(MinkTypography.font(size: 18, weight: .bold, family: .ui))
                    .foregroundStyle(SettingsTheme.ink.color)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("settings.testing.execution.title")

                Text("Run single tests, classes, frameworks, projects, or rerun only failed tests in the current scope.")
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(SettingsTheme.sub.color)
                    .accessibilityIdentifier("settings.testing.execution.description")
            }

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Run tests after build")
                            .font(MinkTypography.font(size: 14, weight: .semibold, family: .ui))
                            .foregroundStyle(SettingsTheme.ink.color)
                        Text("Automatically run affected tests in Test Explorer whenever a local build succeeds in a trusted solution.")
                            .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                            .foregroundStyle(SettingsTheme.sub.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Toggle(isOn: runTestsAfterBuildBinding) {
                        Text("Run tests after build")
                    }
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .accessibilityLabel("Run tests after build")
                    .accessibilityValue(preferences.testingRunTestsAfterBuild ? "On" : "Off")
                    .accessibilityIdentifier("settings.testing.runTestsAfterBuild.toggle")
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)

                cardDivider

                detailRow(label: "Applies to", value: "Trusted solutions only")

                cardDivider

                detailRow(
                    label: "When off",
                    value: "Builds refresh test discovery without executing tests automatically"
                )
            }
            .frame(width: SettingsMetrics.pluginCardWidth, alignment: .leading)
            .background(SettingsTheme.cardSurface.color)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(SettingsTheme.line.color, lineWidth: 1)
            )

            HStack(spacing: 8) {
                MinkIcon(.info, size: 15, tint: SettingsTheme.link.color)
                    .accessibilityHidden(true)
                Text("Applies to trusted solutions only. Restricted workspaces never execute tests automatically.")
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(SettingsTheme.sub.color)
                    .accessibilityIdentifier("settings.testing.execution.footnote")
            }

            VStack(alignment: .leading, spacing: 0) {
                Text("Execution safeguards")
                    .font(MinkTypography.font(size: 13, weight: .semibold, family: .ui))
                    .foregroundStyle(SettingsTheme.ink.color)
                    .padding(.horizontal, 18)
                    .padding(.top, 14)
                    .padding(.bottom, 10)

                detailRow(
                    label: "Parameterized tests",
                    value: "Single data rows that cannot be isolated prompt before running the whole method"
                )

                cardDivider

                detailRow(
                    label: "Cancellation",
                    value: "Cancelling a run clears queued tests as Not run and keeps completed outcomes"
                )

                cardDivider

                detailRow(
                    label: "Rerun failed",
                    value: "Disabled when the current scope has no failed tests; disappeared tests are flagged Unavailable"
                )
            }
            .frame(width: SettingsMetrics.pluginCardWidth, alignment: .leading)
            .background(SettingsTheme.cardSurface.color)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(SettingsTheme.line.color, lineWidth: 1)
            )
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
    }

    private var discoverySectionContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Test discovery")
                    .font(MinkTypography.font(size: 18, weight: .bold, family: .ui))
                    .foregroundStyle(SettingsTheme.ink.color)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("settings.testing.discovery.title")

                Text("Choose when Mink discovers tests and whether automatic discovery runs on trusted solutions.")
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(SettingsTheme.sub.color)
                    .accessibilityIdentifier("settings.testing.discovery.description")
            }

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Discover tests automatically")
                            .font(MinkTypography.font(size: 14, weight: .semibold, family: .ui))
                            .foregroundStyle(SettingsTheme.ink.color)
                        Text("Discover tests when a trusted solution opens. Discovery reads test assemblies but does not execute test bodies.")
                            .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                            .foregroundStyle(SettingsTheme.sub.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Toggle(isOn: autoDiscoveryBinding) {
                        Text("Discover tests automatically")
                    }
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .accessibilityLabel("Discover tests automatically")
                    .accessibilityValue(preferences.testingAutoDiscoveryEnabled ? "On" : "Off")
                    .accessibilityIdentifier("settings.testing.autoDiscovery.toggle")
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)

                cardDivider

                detailRow(label: "Applies to", value: "Trusted solutions only")

                cardDivider

                detailRow(
                    label: "When off",
                    value: "Show Run Discovery on demand; nothing runs when a solution opens"
                )
            }
            .frame(width: SettingsMetrics.pluginCardWidth, alignment: .leading)
            .background(SettingsTheme.cardSurface.color)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(SettingsTheme.line.color, lineWidth: 1)
            )

            HStack(spacing: 8) {
                MinkIcon(.info, size: 15, tint: SettingsTheme.link.color)
                    .accessibilityHidden(true)
                Text("Opt-in for each solution. Restricted workspaces never run discovery automatically.")
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(SettingsTheme.sub.color)
                    .accessibilityIdentifier("settings.testing.discovery.note")
            }

            VStack(alignment: .leading, spacing: 0) {
                Text("Discovery details")
                    .font(MinkTypography.font(size: 13, weight: .semibold, family: .ui))
                    .foregroundStyle(SettingsTheme.ink.color)
                    .padding(.horizontal, 18)
                    .padding(.top, 14)
                    .padding(.bottom, 10)
                    .accessibilityIdentifier("settings.testing.discovery.detailsTitle")

                detailRow(
                    label: "Targets",
                    value: "Every target framework in each test project, kept distinct"
                )

                cardDivider

                detailRow(
                    label: "Runners",
                    value: "xUnit, NUnit and MSTest adapters found in the solution"
                )

                cardDivider

                detailRow(
                    label: "On failure",
                    value: "Keep the last successful list marked Stale and offer Retry"
                )
            }
            .frame(width: SettingsMetrics.pluginCardWidth, alignment: .leading)
            .background(SettingsTheme.cardSurface.color)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(SettingsTheme.line.color, lineWidth: 1)
            )

            Text("Automatic discovery does not run in restricted workspaces.")
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(SettingsTheme.sub.color)
                .accessibilityIdentifier("settings.testing.discovery.footnote")
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
    }

    private func summarySectionContent(
        heading: String,
        description: String,
        cardTitle: String,
        rows: [(String, String)],
        footnote: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text(heading)
                    .font(MinkTypography.font(size: 18, weight: .bold, family: .ui))
                    .foregroundStyle(SettingsTheme.ink.color)
                    .accessibilityAddTraits(.isHeader)
                Text(description)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(SettingsTheme.sub.color)
            }

            VStack(alignment: .leading, spacing: 0) {
                Text(cardTitle)
                    .font(MinkTypography.font(size: 13, weight: .semibold, family: .ui))
                    .foregroundStyle(SettingsTheme.ink.color)
                    .padding(.horizontal, 18)
                    .padding(.top, 14)
                    .padding(.bottom, 10)

                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    if index > 0 {
                        cardDivider
                    }
                    detailRow(label: row.0, value: row.1)
                }
            }
            .frame(width: SettingsMetrics.pluginCardWidth, alignment: .leading)
            .background(SettingsTheme.cardSurface.color)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(SettingsTheme.line.color, lineWidth: 1)
            )

            Text(footnote)
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(SettingsTheme.sub.color)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
    }

    private func detailRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(MinkTypography.font(size: 13, weight: .medium, family: .ui))
                .foregroundStyle(SettingsTheme.ink.color)
                .frame(width: 160, alignment: .leading)
            Text(value)
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(SettingsTheme.sub.color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
    }

    private var cardDivider: some View {
        Rectangle()
            .fill(SettingsTheme.line.color)
            .frame(width: 744, height: 1)
            .padding(.horizontal, 16)
            .accessibilityHidden(true)
    }
}
