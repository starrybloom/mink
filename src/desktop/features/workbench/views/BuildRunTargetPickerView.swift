import MinkDesignSystem
import SwiftUI

/// Target, configuration & framework picker popover (`wzErn`, #92) and the
/// framework reset notice banner (`i0friy`, #92).
@MainActor
public struct BuildRunTargetPickerView: View {
    @Bindable private var buildRun: BuildRunController
    public let maxHeight: CGFloat
    public let maxWidth: CGFloat

    public init(buildRun: BuildRunController, maxHeight: CGFloat = 440, maxWidth: CGFloat = 480) {
        self.buildRun = buildRun
        self.maxHeight = maxHeight
        self.maxWidth = maxWidth
    }

    /// Computes a content-adaptive picker width so runnable application names,
    /// badges, restore labels, and the combination summary render without
    /// premature truncation.
    public static func preferredWidth(for buildRun: BuildRunController, maxWidth: CGFloat = 480) -> CGFloat {
        let rowFont = MinkTypography.nsFont(size: 13, weight: .medium, family: .ui)
        let detailFont = MinkTypography.nsFont(size: 12, weight: .regular, family: .ui)
        let runnable = buildRun.targets.filter { $0.kind == .project && $0.isRunnable && !$0.isTestProject }
        let solutions = buildRun.targets.filter { $0.kind == .solution }

        var widest: CGFloat = 332
        if !runnable.isEmpty {
            let badgeWidth = ceil(MinkTypography.measuredTextWidth("Runnable", font: detailFont))
            for target in runnable {
                let nameWidth = ceil(MinkTypography.measuredTextWidth(target.name, font: rowFont))
                widest = max(widest, 27 + nameWidth + 16 + badgeWidth + 18)
            }
        } else {
            let badgeWidth = ceil(MinkTypography.measuredTextWidth("Solution", font: detailFont))
            for target in solutions {
                let nameWidth = ceil(MinkTypography.measuredTextWidth(target.name, font: rowFont))
                widest = max(widest, 27 + nameWidth + 16 + badgeWidth + 18)
            }
        }

        let restoreText = buildRun.selectedTarget.map { "Restore \($0.name)" } ?? "Restore Dependencies"
        widest = max(widest, 27 + ceil(MinkTypography.measuredTextWidth(restoreText, font: rowFont)) + 18)

        let configTitle = (buildRun.selection?.configuration ?? .debug).title
        let summary: String
        let shortcut: String
        if let target = buildRun.selectedTarget {
            let fw = buildRun.selection?.framework
            switch target.kind {
            case .solution:
                summary = "Build \(target.name) · \(configTitle)"
                shortcut = "⌘B"
            case .project:
                let verb = target.isRunnable ? "Run" : "Build"
                shortcut = target.isRunnable ? "F5" : "⌘B"
                if let fw, !fw.isEmpty {
                    summary = "\(verb) \(target.name) · \(fw) · \(configTitle)"
                } else {
                    summary = "\(verb) \(target.name) · \(configTitle)"
                }
            }
        } else {
            summary = "Select a target"
            shortcut = ""
        }
        let shortcutWidth = shortcut.isEmpty ? 0 : ceil(MinkTypography.measuredTextWidth(shortcut, font: detailFont)) + 16
        widest = max(widest, 27 + ceil(MinkTypography.measuredTextWidth(summary, font: rowFont)) + shortcutWidth + 18)
        return min(max(332, maxWidth), max(332, ceil(widest)))
    }

    private var configuration: BuildConfiguration {
        buildRun.selection?.configuration ?? .debug
    }

    private var selectedTarget: BuildRunTarget? {
        buildRun.selectedTarget
    }

    private var selectedTargetKey: String? {
        selectedTarget?.id ?? buildRun.selection?.targetID
    }

    private func isSelected(_ target: BuildRunTarget) -> Bool {
        selectedTargetKey == target.id || selectedTargetKey == target.path
    }

    private var solutions: [BuildRunTarget] {
        buildRun.targets.filter { $0.kind == .solution }
    }

    private var runnableProjects: [BuildRunTarget] {
        buildRun.targets.filter { $0.kind == .project && $0.isRunnable && !$0.isTestProject }
    }

    private var restoreLabel: String {
        if let target = selectedTarget {
            return "Restore \(target.name)"
        }
        return "Restore Dependencies"
    }

    private var isRunnableSelection: Bool {
        selectedTarget?.kind == .project && selectedTarget?.isRunnable == true
    }

    private var summaryText: String {
        guard let target = selectedTarget else { return "Select a target" }
        let framework = buildRun.selection?.framework
        switch target.kind {
        case .solution:
            return "Build \(target.name) · \(configuration.title)"
        case .project:
            let verb = target.isRunnable ? "Run" : "Build"
            if let framework, !framework.isEmpty {
                return "\(verb) \(target.name) · \(framework) · \(configuration.title)"
            }
            return "\(verb) \(target.name) · \(configuration.title)"
        }
    }

    private var estimatedListHeight: CGFloat {
        if !runnableProjects.isEmpty {
            return runnableProjects.reduce(CGFloat(0)) { total, target in
                let fwHeight: CGFloat = (isSelected(target) && !target.frameworks.isEmpty)
                    ? CGFloat(target.frameworks.count) * 27
                    : 0
                return total + 27 + fwHeight
            }
        }
        if !solutions.isEmpty {
            return CGFloat(solutions.count) * 27
        }
        return 27
    }

    public var body: some View {
        let listMaxHeight = max(100, maxHeight - 86)
        let pickerWidth = Self.preferredWidth(for: buildRun, maxWidth: maxWidth)
        let needsScroll = estimatedListHeight > listMaxHeight
        VStack(alignment: .leading, spacing: 0) {
            if needsScroll {
                ScrollView(.vertical) {
                    targetListContent
                }
                .frame(height: listMaxHeight)
            } else {
                targetListContent
            }
            divider
            restoreRow
            divider
            summaryRow
        }
        .padding(.vertical, 6)
        .frame(width: pickerWidth, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(MinkPalette.popoverSurface.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(MinkPalette.popoverBorder.color, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.18), radius: 16, x: 0, y: 6)
        .onExitCommand {
            buildRun.dismissTargetPicker()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("buildRun.targetPicker")
    }

    private var targetListContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !runnableProjects.isEmpty {
                ForEach(runnableProjects) { target in
                    menuTargetRow(target, detail: "Runnable")
                    if isSelected(target) {
                        frameworkRows(for: target)
                    }
                }
            } else if !solutions.isEmpty {
                ForEach(solutions) { target in
                    menuTargetRow(target, detail: "Solution")
                }
            } else {
                MinkCrispText(
                    "No runnable applications",
                    size: 13,
                    weight: .regular,
                    color: MinkPalette.popoverTextSecondary.color,
                    lineLimit: 1
                )
                .padding(.horizontal, 27)
                .frame(height: 27, alignment: .leading)
                .accessibilityIdentifier("buildRun.targetPicker.empty")
            }
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(MinkPalette.popoverSeparator.color)
            .frame(height: 1)
            .padding(.horizontal, 13)
            .padding(.vertical, 4)
            .accessibilityHidden(true)
    }

    private func menuTargetRow(_ target: BuildRunTarget, detail: String) -> some View {
        let selected = isSelected(target)
        let primaryColor = selected ? MinkPalette.onPrimary.color : MinkPalette.popoverTextPrimary.color
        let secondaryColor = selected ? MinkPalette.onPrimary.color : MinkPalette.popoverTextSecondary.color
        return Button {
            buildRun.selectTarget(id: target.id)
        } label: {
            HStack(spacing: 0) {
                ZStack {
                    if selected {
                        MinkIcon(
                            .check,
                            size: 12,
                            accessibilityLabel: nil,
                            appliesBakedRotation: false,
                            tint: MinkPalette.onPrimary.color
                        )
                    }
                }
                .frame(width: 17, height: 12)
                .accessibilityHidden(true)

                MinkCrispText(
                    target.name,
                    size: 13,
                    weight: selected ? .medium : .regular,
                    color: primaryColor,
                    lineLimit: 1,
                    accessibilityHidden: true
                )
                Spacer(minLength: 12)
                MinkCrispText(
                    detail,
                    size: 12,
                    weight: .regular,
                    color: secondaryColor,
                    lineLimit: 1,
                    accessibilityHidden: true
                )
            }
            .padding(.leading, 5)
            .padding(.trailing, 13)
            .frame(height: 27)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(selected ? MinkPalette.checkpointAccent.color : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 5)
        .accessibilityLabel("\(target.name), \(detail)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("buildRun.targetPicker.target.\(target.name)")
    }

    private func frameworkRows(for target: BuildRunTarget) -> some View {
        let selectedFramework = buildRun.selection?.framework
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(target.frameworks, id: \.self) { framework in
                let isCurrent = selectedFramework == framework
                Button {
                    buildRun.selectFramework(framework)
                } label: {
                    HStack(spacing: 7) {
                        MinkIcon(
                            .check,
                            size: 12,
                            accessibilityLabel: nil,
                            appliesBakedRotation: false,
                            tint: MinkPalette.popoverTextPrimary.color
                        )
                        .opacity(isCurrent ? 1 : 0)
                        .accessibilityHidden(true)
                        MinkCrispText(
                            framework,
                            size: 13,
                            weight: isCurrent ? .medium : .regular,
                            color: MinkPalette.popoverTextPrimary.color,
                            lineLimit: 1,
                            accessibilityHidden: true
                        )
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 19)
                    .padding(.trailing, 18)
                    .frame(height: 27)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(framework)
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                .accessibilityIdentifier("buildRun.targetPicker.framework.\(framework)")
            }
        }
    }

    private var restoreRow: some View {
        Button {
            buildRun.requestRestore()
            buildRun.dismissTargetPicker()
        } label: {
            HStack(spacing: 0) {
                MinkCrispText(
                    restoreLabel,
                    size: 13,
                    weight: .regular,
                    color: MinkPalette.popoverTextPrimary.color,
                    lineLimit: 1,
                    accessibilityHidden: true
                )
                Spacer(minLength: 0)
            }
            .padding(.leading, 27)
            .padding(.trailing, 18)
            .frame(height: 27)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(restoreLabel)
        .accessibilityIdentifier("buildRun.targetPicker.restore")
    }

    private var summaryRow: some View {
        let shortcut = selectedTarget == nil ? "" : (isRunnableSelection ? "F5" : "⌘B")
        return Button {
            if isRunnableSelection {
                buildRun.requestRun()
            } else if selectedTarget != nil {
                buildRun.requestBuild()
            }
            buildRun.dismissTargetPicker()
        } label: {
            HStack(spacing: 8) {
                MinkCrispText(
                    summaryText,
                    size: 13,
                    weight: .medium,
                    color: MinkPalette.popoverTextPrimary.color,
                    horizontalAlignment: .leading,
                    lineLimit: 1,
                    accessibilityHidden: true
                )
                Spacer(minLength: 8)
                if !shortcut.isEmpty {
                    MinkCrispText(
                        shortcut,
                        size: 12,
                        weight: .regular,
                        color: MinkPalette.popoverTextSecondary.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                }
            }
            .padding(.leading, 27)
            .padding(.trailing, 18)
            .frame(height: 28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(selectedTarget == nil)
        .accessibilityLabel(shortcut.isEmpty ? summaryText : "\(summaryText), \(shortcut)")
        .accessibilityIdentifier("buildRun.targetPicker.summary")
    }
}

/// Framework reset notice banner (`i0friy`, #92).
@MainActor
public struct FrameworkResetNoticeBanner: View {
    @Bindable private var buildRun: BuildRunController

    public init(buildRun: BuildRunController) {
        self.buildRun = buildRun
    }

    public var body: some View {
        if let notice = buildRun.frameworkResetNotice {
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(MinkPalette.rail.color)

                HStack(spacing: 8) {
                    MinkIcon(
                        .info,
                        size: 15,
                        accessibilityLabel: nil,
                        appliesBakedRotation: false,
                        tint: MinkPalette.link.color
                    )
                    .accessibilityHidden(true)

                    MinkCrispText(
                        notice,
                        size: 13,
                        weight: .regular,
                        color: MinkPalette.ink.color,
                        horizontalAlignment: .leading,
                        lineLimit: 1,
                        truncationMode: .tail
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button {
                        buildRun.dismissFrameworkResetNotice()
                    } label: {
                        MinkIcon(
                            .x,
                            size: 13,
                            accessibilityLabel: nil,
                            appliesBakedRotation: false,
                            tint: MinkPalette.sub.color
                        )
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss framework reset notice")
                    .accessibilityIdentifier("buildRun.frameworkResetBanner.dismiss")
                }
                .padding(.leading, 17)
                .padding(.trailing, 7)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 31)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(MinkPalette.line.color)
                    .frame(height: 1)
                    .accessibilityHidden(true)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("buildRun.frameworkResetBanner")
        }
    }
}
